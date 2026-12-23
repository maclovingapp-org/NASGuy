import Foundation

/// Non-secret metadata for a saved NAS. Passwords, trusted-device tokens, and
/// certificate pins live in the Keychain, keyed by `id`; nothing secret is
/// ever stored on this type.
struct NASProfile: Identifiable, Codable, Sendable, Hashable {
    var id: UUID
    var displayName: String
    var method: ConnectionMethod
    /// Hostname, IP address, domain, or QuickConnect ID depending on `method`.
    var address: String
    /// HTTPS port (or the HTTP port when `allowInsecureHTTP` is enabled).
    var port: Int
    var username: String
    var rememberPassword: Bool
    var trustThisMac: Bool
    /// Plain HTTP was explicitly enabled for this connection under Advanced.
    /// NAS Guy never falls back to HTTP on its own.
    var allowInsecureHTTP: Bool
    var createdAt: Date
    var lastConnectedAt: Date?
    var lastRoute: ConnectionRoute?
    /// The QuickConnect LAN or direct address that answered last time, and
    /// the QuickConnect ID it was learned for. Tried first on the next
    /// connect so the directory lookup can usually be skipped.
    var lastEndpoint: Endpoint?
    var lastEndpointAddress: String?

    static let defaultHTTPSPort = 5001
    static let defaultHTTPPort = 5000

    init(
        id: UUID = UUID(),
        displayName: String,
        method: ConnectionMethod,
        address: String,
        port: Int = NASProfile.defaultHTTPSPort,
        username: String,
        rememberPassword: Bool = true,
        trustThisMac: Bool = false,
        allowInsecureHTTP: Bool = false,
        createdAt: Date = .now,
        lastConnectedAt: Date? = nil,
        lastRoute: ConnectionRoute? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.method = method
        self.address = address
        self.port = port
        self.username = username
        self.rememberPassword = rememberPassword
        self.trustThisMac = trustThisMac
        self.allowInsecureHTTP = allowInsecureHTTP
        self.createdAt = createdAt
        self.lastConnectedAt = lastConnectedAt
        self.lastRoute = lastRoute
    }

    var scheme: String { allowInsecureHTTP ? "http" : "https" }

    /// Records the route that just worked. Relay addresses are temporary, so
    /// only LAN and direct addresses are remembered.
    mutating func recordRoute(_ candidate: ConnectionCandidate) {
        lastRoute = candidate.route
        if method == .quickConnect, candidate.route != .relay {
            lastEndpoint = candidate.endpoint
            lastEndpointAddress = normalizedAddress
        } else {
            lastEndpoint = nil
            lastEndpointAddress = nil
        }
    }

    /// The remembered address, if it still belongs to this QuickConnect ID.
    var lastWorkingCandidate: ConnectionCandidate? {
        guard method == .quickConnect, let lastEndpoint, lastEndpointAddress == normalizedAddress,
              let lastRoute, lastRoute != .relay else { return nil }
        return ConnectionCandidate(endpoint: lastEndpoint, route: lastRoute, source: "last-working")
    }

    /// The address with scheme, path, and whitespace removed.
    var normalizedAddress: String {
        NASProfile.normalize(address: address, method: method)
    }

    static func normalize(address: String, method: ConnectionMethod) -> String {
        var value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if method == .quickConnect {
            // Accept pasted QuickConnect URLs such as https://quickconnect.to/myid
            if let url = URL(string: value), let host = url.host(), host.contains("quickconnect") {
                let last = url.pathComponents.filter { $0 != "/" }.last
                if let last, !last.isEmpty { value = last }
                else if let first = host.split(separator: ".").first, host.hasSuffix(".quickconnect.to") { value = String(first) }
            }
            return value.lowercased()
        }
        for prefix in ["https://", "http://"] where value.lowercased().hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count))
        }
        if let slash = value.firstIndex(of: "/") { value = String(value[..<slash]) }
        // Strip an explicit port typed into the address field; the port field wins.
        if !value.hasPrefix("["), value.filter({ $0 == ":" }).count == 1, let colon = value.lastIndex(of: ":") {
            value = String(value[..<colon])
        }
        return value.lowercased()
    }
}

/// Validation shared by the connection form and Settings.
enum ProfileValidation {
    enum Issue: Equatable, Sendable {
        case missingName
        case missingAddress
        case invalidAddress
        case invalidQuickConnectID
        case invalidPort
        case missingUsername
        case missingPassword
        case insecureHTTPNotAcknowledged

        var message: String {
            switch self {
            case .missingName: "Give this NAS a name."
            case .missingAddress: "Enter the address of your NAS."
            case .invalidAddress: "This doesn’t look like a hostname or IP address."
            case .invalidQuickConnectID: "QuickConnect IDs use letters, numbers, and hyphens."
            case .invalidPort: "Use a port between 1 and 65535."
            case .missingUsername: "Enter your DSM username."
            case .missingPassword: "Enter your DSM password."
            case .insecureHTTPNotAcknowledged: "Confirm that you understand HTTP is unencrypted."
            }
        }
    }

    static func addressIssue(_ address: String, method: ConnectionMethod) -> Issue? {
        let normalized = NASProfile.normalize(address: address, method: method)
        guard !normalized.isEmpty else { return .missingAddress }
        switch method {
        case .quickConnect:
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
            let valid = normalized.unicodeScalars.allSatisfy { allowed.contains($0) } && !normalized.hasPrefix("-")
            return valid ? nil : .invalidQuickConnectID
        case .direct, .ddns:
            if normalized.hasPrefix("[") && normalized.hasSuffix("]") { return nil }
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-:_"))
            let valid = normalized.unicodeScalars.allSatisfy { allowed.contains($0) } && !normalized.hasPrefix(".") && !normalized.hasPrefix("-")
            return valid ? nil : .invalidAddress
        }
    }

    static func portIssue(_ port: Int) -> Issue? {
        (1...65_535).contains(port) ? nil : .invalidPort
    }
}
