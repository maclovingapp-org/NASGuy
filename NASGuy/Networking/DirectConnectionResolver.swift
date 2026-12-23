import Foundation

/// Resolves direct hostname/IP and DDNS/custom-domain profiles to a single
/// candidate. HTTPS is always used unless the profile explicitly enabled HTTP
/// for a trusted local network; there is no automatic downgrade.
struct DirectConnectionResolver: ConnectionResolving {
    func candidates(for profile: NASProfile) async throws -> [ConnectionCandidate] {
        let host = profile.normalizedAddress
        guard !host.isEmpty else { throw DSMError.nasUnreachable }
        if profile.allowInsecureHTTP, !AddressClassifier.isLocal(host) {
            // HTTP is only ever offered for local-network addresses.
            throw DSMError.insecureTransportNotAllowed
        }
        let endpoint = Endpoint(scheme: profile.scheme, host: host, port: profile.port)
        let route: ConnectionRoute = AddressClassifier.isLocal(host) ? .local : .directRemote
        let source = profile.method == .ddns ? "ddns" : "direct"
        return [ConnectionCandidate(endpoint: endpoint, route: route, source: source,
                                    probeTimeout: route == .local ? 5 : 8)]
    }
}
