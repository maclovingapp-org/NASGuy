import Foundation

/// Which DSM service QuickConnect should locate.
enum SynologyService: String, Sendable {
    case dsm

    /// QuickConnect service identifiers, HTTPS first.
    var quickConnectServiceIDs: [String] {
        switch self {
        case .dsm: ["dsm_portal_https", "dsm_portal"]
        }
    }
}

/// Resolves a QuickConnect ID into candidate endpoints.
protocol QuickConnectResolving: Sendable {
    func resolve(id: String, service: SynologyService) async throws -> [ConnectionCandidate]
    /// Relay routes that need extra setup, requested only after every
    /// LAN and direct candidate from `resolve` failed.
    func relayCandidates(id: String, service: SynologyService) async -> [ConnectionCandidate]
}

extension QuickConnectResolving {
    func relayCandidates(id: String, service: SynologyService) async -> [ConnectionCandidate] { [] }
}

/// Minimal network surface the QuickConnect adapter needs; injectable for
/// fixture-driven tests.
protocol QuickConnectTransport: Sendable {
    func postJSON(_ url: URL, body: Data, timeout: TimeInterval) async throws -> Data
}

/// Live QuickConnect directory transport. Uses normal system trust only —
/// Synology's directory servers present publicly trusted certificates, so no
/// pinning or override applies here.
struct URLSessionQuickConnectTransport: QuickConnectTransport {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    func postJSON(_ url: URL, body: Data, timeout: TimeInterval) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw DSMError.quickConnectResolutionFailed("Synology’s QuickConnect service didn’t respond normally.")
            }
            return data
        } catch let error as DSMError {
            throw error
        } catch {
            let mapped = error.asDSMError
            if mapped == .offline { throw mapped }
            throw DSMError.quickConnectResolutionFailed("NAS Guy couldn’t reach Synology’s QuickConnect service.")
        }
    }
}

/// QuickConnect resolution adapter.
///
/// Synology documents QuickConnect's connectivity model (LAN → direct →
/// relay) in its white paper, but the directory protocol itself is not a
/// public SDK. Every undocumented request and response structure is confined
/// to this type and covered by fixtures; the rest of the app only sees
/// `ConnectionCandidate`s. If the protocol changes, resolution fails with a
/// clear message suggesting a DDNS name or direct address instead.
actor QuickConnectResolver: QuickConnectResolving {
    private let transport: QuickConnectTransport
    private let directoryHosts: [String]
    /// Directory answers without relay details, kept so a tunnel can be
    /// requested later if LAN and direct routes don't answer.
    private var tunnelPending: [String: ServerInfo] = [:]
    static let requestTimeout: TimeInterval = 8

    init(transport: QuickConnectTransport = URLSessionQuickConnectTransport(),
         directoryHosts: [String] = ["global.quickconnect.to"]) {
        self.transport = transport
        self.directoryHosts = directoryHosts
    }

    func resolve(id: String, service: SynologyService) async throws -> [ConnectionCandidate] {
        let serverID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !serverID.isEmpty else { throw DSMError.quickConnectResolutionFailed("Enter a QuickConnect ID.") }

        let info = try await serverInfo(serverID: serverID, service: service, hosts: directoryHosts)
        // Setting up a relay tunnel is a second round trip to Synology; defer
        // it until LAN and direct routes have been tried (`relayCandidates`).
        tunnelPending[serverID] = !info.hasRelay && info.controlHost != nil ? info : nil
        let candidates = QuickConnectResolver.candidates(from: info, serverID: serverID)
        DiagnosticJournal.note("quickconnect", .info,
                               "Resolved \(candidates.count) candidates (local \(candidates.filter { $0.route == .local }.count), direct \(candidates.filter { $0.route == .directRemote }.count), relay \(candidates.filter { $0.route == .relay }.count))")
        return candidates
    }

    func relayCandidates(id: String, service: SynologyService) async -> [ConnectionCandidate] {
        let serverID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard var info = tunnelPending[serverID], let controlHost = info.controlHost else { return [] }
        tunnelPending[serverID] = nil
        // A failure here is not fatal; the caller reports the earlier failure.
        guard let tunnel = try? await requestTunnel(serverID: serverID, service: service, controlHost: controlHost) else { return [] }
        info.merge(tunnel)
        let relays = QuickConnectResolver.candidates(from: info, serverID: serverID).filter { $0.route == .relay }
        DiagnosticJournal.note("quickconnect", .info, "Relay tunnel requested (\(relays.count) candidates)")
        return relays
    }

    // MARK: Directory protocol (undocumented; isolated here)

    struct ServerInfo: Sendable, Equatable {
        var httpsPort: Int?
        var externalPort: Int?
        var lanHosts: [String] = []
        var interfaceIPs: [String] = []
        var smartDNSHost: String?
        var ddns: String?
        var fqdn: String?
        var externalIP: String?
        var relayDomain: String?
        var relayIP: String?
        var relayPort: Int?
        var relayRegion: String?
        var controlHost: String?

        var hasRelay: Bool { (relayDomain != nil || relayIP != nil) && relayPort != nil }

        mutating func merge(_ other: ServerInfo) {
            relayDomain = relayDomain ?? other.relayDomain
            relayIP = relayIP ?? other.relayIP
            relayPort = relayPort ?? other.relayPort
            relayRegion = relayRegion ?? other.relayRegion
        }
    }

    private func serverInfo(serverID: String, service: SynologyService, hosts: [String], depth: Int = 0) async throws -> ServerInfo {
        var lastError: DSMError = .quickConnectResolutionFailed("QuickConnect couldn’t find this ID.")
        for host in hosts {
            guard let url = URL(string: "https://\(host)/Serv.php") else { continue }
            let body = QuickConnectResolver.serverInfoRequestBody(serverID: serverID, service: service)
            let data: Data
            do {
                data = try await transport.postJSON(url, body: body, timeout: Self.requestTimeout)
            } catch {
                lastError = error.asDSMError == .offline ? .offline : .quickConnectResolutionFailed("NAS Guy couldn’t reach Synology’s QuickConnect service.")
                continue
            }
            switch try QuickConnectResolver.parseServerInfo(data) {
            case .found(let info):
                return info
            case .redirect(let sites) where depth < 2 && !sites.isEmpty:
                return try await serverInfo(serverID: serverID, service: service, hosts: sites, depth: depth + 1)
            case .redirect:
                lastError = .quickConnectResolutionFailed("QuickConnect redirected too many times.")
            case .notFound:
                throw DSMError.quickConnectResolutionFailed("QuickConnect doesn’t recognize this ID. Check the spelling, and make sure QuickConnect is enabled in DSM.")
            case .unavailable:
                lastError = .quickConnectResolutionFailed("This NAS isn’t currently available through QuickConnect.")
            }
        }
        throw lastError
    }

    private func requestTunnel(serverID: String, service: SynologyService, controlHost: String) async throws -> ServerInfo {
        guard let url = URL(string: "https://\(controlHost)/Serv.php") else { throw DSMError.quickConnectResolutionFailed("") }
        let command: JSONValue = [
            "command": "request_tunnel", "version": 1, "serverID": .string(serverID),
            "id": .string(service.quickConnectServiceIDs[0]), "is_gofile": false, "path": "",
        ]
        let data = try await transport.postJSON(url, body: Data(command.jsonText.utf8), timeout: Self.requestTimeout)
        let root = try JSONValue.parse(data)
        let entry = root.array?.first ?? root
        guard (entry["errno"]?.int ?? 0) == 0 else { throw DSMError.quickConnectResolutionFailed("") }
        var info = ServerInfo()
        let serviceInfo = entry["service"]
        info.relayDomain = serviceInfo?["relay_dn"]?.nonEmptyString
        info.relayIP = serviceInfo?["relay_ip"]?.nonEmptyString
        info.relayPort = serviceInfo?["relay_port"]?.int.flatMap { $0 > 0 ? $0 : nil }
        info.relayRegion = entry["env"]?["relay_region"]?.nonEmptyString
        return info
    }

    enum ParseResult: Equatable {
        case found(ServerInfo)
        case redirect([String])
        case notFound
        case unavailable
    }

    static func serverInfoRequestBody(serverID: String, service: SynologyService) -> Data {
        let commands: [JSONValue] = service.quickConnectServiceIDs.map { serviceID in
            [
                "version": 1, "command": "get_server_info", "stop_when_error": false, "stop_when_success": false,
                "id": .string(serviceID), "serverID": .string(serverID), "is_gofile": false, "path": "",
            ]
        }
        return Data(JSONValue.array(commands).jsonText.utf8)
    }

    /// Parses a `get_server_info` response (an array with one entry per
    /// requested service, or a single object). Prefers the HTTPS service entry.
    static func parseServerInfo(_ data: Data) throws -> ParseResult {
        let root = try JSONValue.parse(data)
        let entries = root.array ?? [root]
        var redirectSites: [String] = []
        var sawNotFound = false
        for entry in entries {
            let errno = entry["errno"]?.int ?? 0
            if errno != 0 {
                if let sites = entry["sites"]?.array?.compactMap(\.nonEmptyString), !sites.isEmpty {
                    redirectSites.append(contentsOf: sites)
                } else if errno == 4 || errno == 30 {
                    sawNotFound = true
                }
                continue
            }
            var info = ServerInfo()
            let server = entry["server"]
            let service = entry["service"]
            let smartDNS = entry["smartdns"]
            info.httpsPort = service?["port"]?.int
            info.externalPort = service?["ext_port"]?.int.flatMap { $0 > 0 ? $0 : nil }
            info.lanHosts = smartDNS?["lan"]?.array?.compactMap(\.nonEmptyString) ?? []
            info.smartDNSHost = smartDNS?["host"]?.nonEmptyString
            info.interfaceIPs = server?["interface"]?.array?.compactMap { $0["ip"]?.nonEmptyString } ?? []
            info.ddns = server?["ddns"]?.nonEmptyString
            info.fqdn = server?["fqdn"]?.nonEmptyString
            info.externalIP = server?["external"]?["ip"]?.nonEmptyString
            info.relayDomain = service?["relay_dn"]?.nonEmptyString
            info.relayIP = service?["relay_ip"]?.nonEmptyString
            info.relayPort = service?["relay_port"]?.int.flatMap { $0 > 0 ? $0 : nil }
            info.relayRegion = entry["env"]?["relay_region"]?.nonEmptyString
            info.controlHost = entry["env"]?["control_host"]?.nonEmptyString
            if info.httpsPort != nil || info.hasRelay || !info.lanHosts.isEmpty {
                return .found(info)
            }
        }
        if !redirectSites.isEmpty { return .redirect(Array(Set(redirectSites)).sorted()) }
        if sawNotFound { return .notFound }
        return .unavailable
    }

    /// Orders candidates: LAN names with valid certificates, raw LAN IPs,
    /// direct external addresses, then relays. Duplicates are removed.
    static func candidates(from info: ServerInfo, serverID: String) -> [ConnectionCandidate] {
        var result: [ConnectionCandidate] = []
        var seen = Set<Endpoint>()
        func add(_ host: String?, _ port: Int?, _ route: ConnectionRoute, _ source: String) {
            guard let host, !host.isEmpty, let port, port > 0 else { return }
            let endpoint = Endpoint(scheme: "https", host: host, port: port)
            guard seen.insert(endpoint).inserted else { return }
            result.append(ConnectionCandidate(endpoint: endpoint, route: route, source: source))
        }
        let internalPort = info.httpsPort ?? 5001
        for host in info.lanHosts { add(host, internalPort, .local, "smartdns-lan") }
        for ip in info.interfaceIPs where AddressClassifier.isLocal(ip) { add(ip, internalPort, .local, "lan-ip") }
        let externalPort = info.externalPort ?? internalPort
        add(info.smartDNSHost, externalPort, .directRemote, "smartdns-wan")
        add(info.ddns, externalPort, .directRemote, "ddns")
        add(info.fqdn, externalPort, .directRemote, "fqdn")
        if info.externalPort != nil { add(info.externalIP, externalPort, .directRemote, "wan-ip") }
        add(info.relayDomain, info.relayPort, .relay, "relay-dn")
        add(info.relayIP, info.relayPort, .relay, "relay-ip")
        if let region = info.relayRegion {
            add("\(serverID).\(region).quickconnect.to", 443, .relay, "relay-portal")
        }
        return result
    }
}

/// Adapts QuickConnect resolution to the profile-level resolver interface.
struct QuickConnectConnectionResolver: ConnectionResolving {
    let resolver: QuickConnectResolving

    func candidates(for profile: NASProfile) async throws -> [ConnectionCandidate] {
        try await resolver.resolve(id: profile.normalizedAddress, service: .dsm)
    }

    func fallbackCandidates(for profile: NASProfile) async -> [ConnectionCandidate] {
        await resolver.relayCandidates(id: profile.normalizedAddress, service: .dsm)
    }
}
