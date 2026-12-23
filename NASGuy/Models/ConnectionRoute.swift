import Foundation

/// The network path currently used to reach the NAS.
enum ConnectionRoute: String, Codable, Sendable, Hashable, CaseIterable {
    case local
    case directRemote
    case relay

    var title: String {
        switch self {
        case .local: "Local"
        case .directRemote: "Direct remote"
        case .relay: "QuickConnect relay"
        }
    }

    var symbol: String {
        switch self {
        case .local: "house"
        case .directRemote: "globe"
        case .relay: "arrow.triangle.branch"
        }
    }

    /// Calm explanation shown where the route is displayed; relays are slower
    /// but not an error.
    var explanation: String {
        switch self {
        case .local: "Connected over your local network."
        case .directRemote: "Connected directly over the internet."
        case .relay: "Connected through Synology’s QuickConnect relay. Transfers may be slower than a direct connection."
        }
    }

    /// Lower is preferred when choosing between candidates.
    var preference: Int {
        switch self {
        case .local: 0
        case .directRemote: 1
        case .relay: 2
        }
    }
}

/// A concrete scheme/host/port triple.
struct Endpoint: Codable, Sendable, Hashable, CustomStringConvertible {
    var scheme: String
    var host: String
    var port: Int

    var isSecure: Bool { scheme == "https" }

    var baseURL: URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host.hasPrefix("[") ? String(host.dropFirst().dropLast()) : host
        components.port = port
        components.path = "/"
        return components.url ?? URL(string: "\(scheme)://localhost")!
    }

    func url(forPath path: String) -> URL {
        baseURL.appending(path: "webapi").appending(path: path)
    }

    /// Host and port without scheme; used as the key for per-host TLS failures.
    var authority: String { "\(host):\(port)" }

    var description: String { "\(scheme)://\(host):\(port)" }
}

/// A possible way to reach a NAS, produced by a resolver and verified by the
/// prober before any credentials are sent.
struct ConnectionCandidate: Sendable, Hashable {
    var endpoint: Endpoint
    var route: ConnectionRoute
    /// Diagnostic label ("smartdns-lan", "ddns", "relay") — never user data.
    var source: String
    /// Probe timeout appropriate for the route.
    var probeTimeout: TimeInterval

    init(endpoint: Endpoint, route: ConnectionRoute, source: String, probeTimeout: TimeInterval? = nil) {
        self.endpoint = endpoint
        self.route = route
        self.source = source
        self.probeTimeout = probeTimeout ?? {
            switch route {
            case .local: 3
            case .directRemote: 6
            case .relay: 10
            }
        }()
    }
}

/// Classifies an address as local-network or internet.
enum AddressClassifier {
    static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa") { return true }
        if !host.contains(".") && !host.contains(":") { return true } // bare NetBIOS/mDNS-style name
        let octets = host.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4, host.split(separator: ".").count == 4 {
            switch (octets[0], octets[1]) {
            case (10, _), (127, _), (192, 168), (169, 254): return true
            case (172, let second) where (16...31).contains(second): return true
            case (100, let second) where (64...127).contains(second): return true // CGNAT / Tailscale-style
            default: return false
            }
        }
        if host.contains(":") {
            return host.hasPrefix("fe80") || host.hasPrefix("fc") || host.hasPrefix("fd") || host == "::1"
        }
        return false
    }
}
