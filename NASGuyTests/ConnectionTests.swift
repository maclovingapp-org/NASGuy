import Security
import XCTest
@testable import NASGuy

/// Direct/DDNS/QuickConnect resolution, candidate probing, route caching,
/// and certificate trust.
final class ConnectionTests: XCTestCase {
    private func profile(_ method: ConnectionMethod, _ address: String, port: Int = 5001, http: Bool = false) -> NASProfile {
        NASProfile(displayName: "Test", method: method, address: address, port: port, username: "admin", allowInsecureHTTP: http)
    }

    // MARK: Direct and DDNS

    func testDirectHTTPSCandidateAndLocalRoute() async throws {
        let candidates = try await DirectConnectionResolver().candidates(for: profile(.direct, " https://192.168.1.20:5001/ "))
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates[0].endpoint, Endpoint(scheme: "https", host: "192.168.1.20", port: 5001))
        XCTAssertEqual(candidates[0].route, .local)
    }

    func testDDNSAndCustomDomainAreDirectRemote() async throws {
        let ddns = try await DirectConnectionResolver().candidates(for: profile(.ddns, "Example.Synology.me", port: 443))
        XCTAssertEqual(ddns[0].endpoint.host, "example.synology.me")
        XCTAssertEqual(ddns[0].endpoint.port, 443)
        XCTAssertEqual(ddns[0].route, .directRemote)
        XCTAssertEqual(ddns[0].endpoint.scheme, "https")
    }

    func testHTTPOnlyWhenExplicitAndLocal() async throws {
        let local = try await DirectConnectionResolver().candidates(for: profile(.direct, "diskstation.local", port: 5000, http: true))
        XCTAssertEqual(local[0].endpoint.scheme, "http")
        await assertThrows(.insecureTransportNotAllowed) {
            try await DirectConnectionResolver().candidates(for: self.profile(.ddns, "example.synology.me", port: 5000, http: true))
        }
    }

    func testNoAutomaticHTTPDowngrade() async throws {
        // HTTPS fails; the router must not try plain HTTP on its own.
        let transport = ScriptedTransport { _ in throw DSMError.nasUnreachable }
        let router = ConnectionRouter(direct: DirectConnectionResolver(), quickConnect: DirectConnectionResolver())
        await assertThrows(.nasUnreachable) {
            try await router.route(for: self.profile(.direct, "192.168.1.20"), transport: transport)
        }
        XCTAssertTrue(transport.recorded.allSatisfy { $0.url.scheme == "https" })
        XCTAssertFalse(transport.recorded.isEmpty)
    }

    func testAddressClassification() {
        for local in ["10.0.0.4", "172.20.1.1", "192.168.1.64", "169.254.1.1", "nas.local", "diskstation", "fd00::1", "100.72.1.2"] {
            XCTAssertTrue(AddressClassifier.isLocal(local), local)
        }
        for remote in ["8.8.8.8", "172.32.0.1", "example.synology.me", "203.0.113.10"] {
            XCTAssertFalse(AddressClassifier.isLocal(remote), remote)
        }
    }

    func testProfileNormalizationAndValidation() {
        XCTAssertEqual(NASProfile.normalize(address: "https://quickconnect.to/My-NAS", method: .quickConnect), "my-nas")
        XCTAssertEqual(NASProfile.normalize(address: "HTTPS://NAS.Example.com:5001/webman", method: .ddns), "nas.example.com")
        XCTAssertNil(ProfileValidation.addressIssue("my-nas", method: .quickConnect))
        XCTAssertEqual(ProfileValidation.addressIssue("my nas!", method: .quickConnect), .invalidQuickConnectID)
        XCTAssertEqual(ProfileValidation.addressIssue("", method: .direct), .missingAddress)
        XCTAssertEqual(ProfileValidation.portIssue(70000), .invalidPort)
    }

    // MARK: QuickConnect

    func testQuickConnectRequestBodyAsksForHTTPSFirst() throws {
        let body = try JSONValue.parse(QuickConnectResolver.serverInfoRequestBody(serverID: "fixtureid", service: .dsm))
        XCTAssertEqual(body[0]?["id"]?.string, "dsm_portal_https")
        XCTAssertEqual(body[0]?["serverID"]?.string, "fixtureid")
        XCTAssertEqual(body[0]?["command"]?.string, "get_server_info")
    }

    func testQuickConnectCandidateOrderingPrefersLocalThenDirectThenRelay() throws {
        guard case .found(let info) = try QuickConnectResolver.parseServerInfo(Fixture.data("qc_server_info")) else {
            return XCTFail("expected server info")
        }
        let candidates = QuickConnectResolver.candidates(from: info, serverID: "fixtureid")
        let routes = candidates.map(\.route)
        XCTAssertEqual(routes, routes.sorted { $0.preference < $1.preference }, "grouped local → direct → relay")
        XCTAssertEqual(candidates.first?.endpoint.host, "192-168-1-20.fixtureid.direct.quickconnect.to", "LAN name with a valid certificate first")
        XCTAssertEqual(candidates.first?.endpoint.port, 5001)
        XCTAssertTrue(candidates.contains { $0.endpoint.host == "192.168.1.20" && $0.route == .local })
        XCTAssertTrue(candidates.contains { $0.endpoint.host == "fixtureid.direct.quickconnect.to" && $0.endpoint.port == 15001 && $0.route == .directRemote })
        XCTAssertTrue(candidates.contains { $0.endpoint.host == "fixture.synology.me" && $0.route == .directRemote })
        XCTAssertTrue(candidates.contains { $0.endpoint.host == "203.0.113.10" && $0.route == .directRemote })
        XCTAssertTrue(candidates.contains { $0.endpoint.host == "synr-de1.fixtureid.direct.quickconnect.to" && $0.endpoint.port == 43210 && $0.route == .relay })
        XCTAssertTrue(candidates.contains { $0.endpoint.host == "fixtureid.de.quickconnect.to" && $0.route == .relay })
        XCTAssertFalse(candidates.contains { $0.endpoint.host == "NULL" }, "DSM's NULL placeholder is ignored")
        XCTAssertTrue(candidates.allSatisfy { $0.endpoint.scheme == "https" })
        XCTAssertEqual(Set(candidates.map(\.endpoint)).count, candidates.count, "no duplicates")
    }

    func testQuickConnectRedirectAndNotFound() throws {
        XCTAssertEqual(try QuickConnectResolver.parseServerInfo(Fixture.data("qc_redirect")), .redirect(["cnc.quickconnect.to", "usc.quickconnect.to"]))
        XCTAssertEqual(try QuickConnectResolver.parseServerInfo(Fixture.data("qc_not_found")), .notFound)
    }

    func testQuickConnectFollowsRedirectAndRequestsTunnelWhenNoRelay() async throws {
        let transport = MockQuickConnectTransport { url, body in
            let text = String(decoding: body, as: UTF8.self)
            switch (url.host() ?? "", text.contains("request_tunnel")) {
            case ("global.quickconnect.to", _): return Fixture.data("qc_redirect")
            case ("cnc.quickconnect.to", _): return Fixture.data("qc_no_relay")
            case ("cc9.quickconnect.to", true): return Fixture.data("qc_tunnel")
            default: throw DSMError.nasUnreachable
            }
        }
        let resolver = QuickConnectResolver(transport: transport)
        let candidates = try await resolver.resolve(id: "FixtureID", service: .dsm)
        XCTAssertEqual(candidates.first?.route, .local)
        XCTAssertEqual(transport.requestedHosts.first, "global.quickconnect.to")
        XCTAssertFalse(transport.requestedHosts.contains("cc9.quickconnect.to"), "no tunnel until LAN and direct routes have failed")

        let relays = await resolver.relayCandidates(id: "FixtureID", service: .dsm)
        XCTAssertTrue(relays.allSatisfy { $0.route == .relay })
        XCTAssertTrue(relays.contains { $0.endpoint.host == "synr-us1.fixtureid.direct.quickconnect.to" && $0.endpoint.port == 44000 })
        XCTAssertTrue(transport.requestedHosts.contains("cc9.quickconnect.to"), "relay tunnel requested from the control host")
    }

    func testQuickConnectUnknownIDGivesHonestFallbackMessage() async {
        let resolver = QuickConnectResolver(transport: MockQuickConnectTransport { _, _ in Fixture.data("qc_not_found") })
        do {
            _ = try await resolver.resolve(id: "nope", service: .dsm)
            XCTFail("expected failure")
        } catch {
            guard case .quickConnectResolutionFailed(let reason) = error.asDSMError else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("doesn’t recognize"))
            XCTAssertTrue((error.asDSMError.presentation.recovery ?? "").contains("DDNS"), "suggests a DDNS name or direct address")
        }
    }

    // MARK: Probing and routing

    func testProberPrefersLocalAndFallsBackToRelayWhenDirectTimesOut() async throws {
        let transport = ScriptedTransport { request in
            switch request.url.host() ?? "" {
            case "10.0.0.5": throw DSMError.nasUnreachable
            case "direct.example.test": throw DSMError.timeout
            case "relay.example.test": return Data(#"{"success":true,"data":{"SYNO.API.Auth":{"path":"entry.cgi","minVersion":1,"maxVersion":7}}}"#.utf8)
            default: throw DSMError.nasUnreachable
            }
        }
        let candidates = [
            ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "relay.example.test", port: 443), route: .relay, source: "relay"),
            ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "10.0.0.5", port: 5001), route: .local, source: "lan"),
            ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "direct.example.test", port: 5001), route: .directRemote, source: "wan"),
        ]
        let winner = try await ConnectionProber(transport: transport).firstReachable(candidates)
        XCTAssertEqual(winner.route, .relay)
        let order = transport.recorded.map { $0.url.host() ?? "" }
        XCTAssertEqual(order.first, "10.0.0.5", "local is probed before anything else")
        XCTAssertEqual(order.last, "relay.example.test", "relay is tried last")
    }

    func testProberRejectsEndpointsThatDontLookLikeDSM() async {
        let transport = ScriptedTransport { _ in Data(#"{"success":true,"data":{"SomethingElse":{}}}"#.utf8) }
        let candidate = ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "router.local", port: 443), route: .local, source: "lan")
        do {
            _ = try await ConnectionProber(transport: transport).firstReachable([candidate])
            XCTFail("expected rejection")
        } catch {
            guard case .malformedResponse = error.asDSMError else { return XCTFail("\(error)") }
        }
    }

    func testProberSurfacesTrustDecisionBeforeGenericFailure() async {
        let info = CertificateInfo(subject: "nas", issuer: "nas", validFrom: nil, validUntil: nil, sha256Fingerprint: "AA",
                                   requestedHost: "10.0.0.5", hostnameMatches: false, isSelfSigned: true)
        let transport = ScriptedTransport { request in
            if request.url.host() == "10.0.0.5" { throw DSMError.untrustedCertificate(info) }
            throw DSMError.timeout
        }
        let candidates = [
            ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "10.0.0.5", port: 5001), route: .local, source: "lan"),
            ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "wan.example.test", port: 5001), route: .directRemote, source: "wan"),
        ]
        await assertThrows(.untrustedCertificate(info)) {
            try await ConnectionProber(transport: transport).firstReachable(candidates)
        }
    }

    func testRouterCachesRouteAndReresolvesAfterNetworkChange() async throws {
        let resolver = CountingResolver()
        let transport = ScriptedTransport { _ in Data(#"{"success":true,"data":{"SYNO.API.Auth":{"path":"entry.cgi","minVersion":1,"maxVersion":7}}}"#.utf8) }
        let router = ConnectionRouter(direct: resolver, quickConnect: resolver)
        let nas = profile(.quickConnect, "fixtureid")
        _ = try await router.route(for: nas, transport: transport)
        _ = try await router.route(for: nas, transport: transport)
        var count = await resolver.count
        XCTAssertEqual(count, 1, "cached route reused")
        await router.invalidateAll() // network path changed
        _ = try await router.route(for: nas, transport: transport)
        count = await resolver.count
        XCTAssertEqual(count, 2, "re-resolved after a network change")
        await router.reportFailure(profileID: nas.id)
        await router.reportFailure(profileID: nas.id)
        let cached = await router.cachedRoute(for: nas.id)
        XCTAssertNil(cached, "repeated failure drops the cached route")
    }

    func testQuickConnectUnreachableRoutesGiveHonestError() async {
        let transport = ScriptedTransport { _ in throw DSMError.nasUnreachable }
        let router = ConnectionRouter(direct: DirectConnectionResolver(), quickConnect: CountingResolver())
        do {
            _ = try await router.route(for: profile(.quickConnect, "fixtureid"), transport: transport)
            XCTFail("expected failure")
        } catch {
            guard case .quickConnectResolutionFailed = error.asDSMError else { return XCTFail("\(error)") }
        }
    }

    func testRouterTriesLastWorkingQuickConnectAddressFirst() async throws {
        let ok = Data(#"{"success":true,"data":{"SYNO.API.Auth":{"path":"entry.cgi","minVersion":1,"maxVersion":7}}}"#.utf8)
        let transport = ScriptedTransport { request in
            guard request.url.host() == "192.168.1.20" else { throw DSMError.timeout }
            return ok
        }
        let router = ConnectionRouter(direct: DirectConnectionResolver(), quickConnect: CountingResolver())
        var nas = profile(.quickConnect, "fixtureid")
        nas.recordRoute(ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "192.168.1.20", port: 5001), route: .local, source: "lan-ip"))
        let route = try await router.route(for: nas, transport: transport)
        XCTAssertEqual(route.candidate.endpoint.host, "192.168.1.20")
        XCTAssertEqual(route.candidate.route, .local)

        // A remembered address never carries over to a different QuickConnect ID.
        var other = nas
        other.address = "someoneelse"
        XCTAssertNil(other.lastWorkingCandidate)
        // Relay addresses are temporary and never remembered.
        nas.recordRoute(ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "relay.example.test", port: 443), route: .relay, source: "relay"))
        XCTAssertNil(nas.lastWorkingCandidate)
    }

    func testRouterFallsBackToStaleAddressFailureThenDirectory() async throws {
        let ok = Data(#"{"success":true,"data":{"SYNO.API.Auth":{"path":"entry.cgi","minVersion":1,"maxVersion":7}}}"#.utf8)
        let transport = ScriptedTransport { request in
            guard request.url.host() == "nas.example.test" else { throw DSMError.nasUnreachable }
            return ok
        }
        let router = ConnectionRouter(direct: DirectConnectionResolver(), quickConnect: CountingResolver())
        var nas = profile(.quickConnect, "fixtureid")
        nas.recordRoute(ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "10.9.9.9", port: 5001), route: .local, source: "lan-ip"))
        let route = try await router.route(for: nas, transport: transport)
        XCTAssertEqual(route.candidate.endpoint.host, "nas.example.test", "the directory's answer is used when the old address is gone")
    }

    func testRelayTunnelIsOnlyRequestedAfterOtherRoutesFail() async throws {
        let ok = Data(#"{"success":true,"data":{"SYNO.API.Auth":{"path":"entry.cgi","minVersion":1,"maxVersion":7}}}"#.utf8)
        let transport = ScriptedTransport { request in
            guard request.url.host() == "relay.example.test" else { throw DSMError.nasUnreachable }
            return ok
        }
        let resolver = RelayFallbackResolver()
        let router = ConnectionRouter(direct: DirectConnectionResolver(), quickConnect: resolver)
        let route = try await router.route(for: profile(.quickConnect, "fixtureid"), transport: transport)
        XCTAssertEqual(route.candidate.route, .relay)
        let asked = await resolver.fallbackRequests
        XCTAssertEqual(asked, 1)
    }

    // MARK: Certificates

    func testSelfSignedCertificateIsUntrustedWithDetails() throws {
        let cert = Fixture.certificate("cert-ss")
        let outcome = CertificateTrustEvaluator.evaluate(trust: Fixture.trust(for: [cert], host: "nas.test"), host: "nas.test", pinnedFingerprint: nil)
        guard case .untrusted(let info) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(info.subject, "nas.test")
        XCTAssertTrue(info.isSelfSigned)
        XCTAssertTrue(info.hostnameMatches)
        XCTAssertEqual(info.sha256Fingerprint.split(separator: ":").count, 32)
        XCTAssertNotNil(info.validFrom)
        XCTAssertNotNil(info.validUntil)
        XCTAssertTrue(info.issuer.contains("nas.test") || info.issuer.contains("Fixture NAS"))
    }

    func testPinnedCertificateIsTrustedOnlyForExactMatch() throws {
        let cert = Fixture.certificate("cert-ss")
        let fingerprint = CertificateTrustEvaluator.describe(cert, requestedHost: "nas.test").sha256Fingerprint
        let pinned = CertificateTrustEvaluator.evaluate(trust: Fixture.trust(for: [cert], host: "nas.test"), host: "nas.test",
                                                        pinnedFingerprint: fingerprint.lowercased().replacingOccurrences(of: ":", with: ""))
        XCTAssertEqual(pinned, .trustedByPin, "fingerprint formatting is normalized")
    }

    func testChangedCertificateIsBlockedAndShowsBothFingerprints() throws {
        let original = CertificateTrustEvaluator.describe(Fixture.certificate("cert-ss"), requestedHost: "nas.test").sha256Fingerprint
        let replacement = Fixture.certificate("cert-ss2")
        let outcome = CertificateTrustEvaluator.evaluate(trust: Fixture.trust(for: [replacement], host: "nas.test"), host: "nas.test", pinnedFingerprint: original)
        guard case .changed(let pinned, let presented) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(pinned, original)
        XCTAssertNotEqual(presented.sha256Fingerprint, original)
        XCTAssertEqual(outcome.error, .certificateChanged(pinnedFingerprint: original, presented: presented))
    }

    func testHostMismatchIsReportedSeparately() throws {
        let leaf = Fixture.certificate("cert-leaf")
        let ca = Fixture.certificate("cert-ca")
        // With a trusted CA, the only problem is the name.
        let mismatch = CertificateTrustEvaluator.evaluate(trust: Fixture.trust(for: [leaf, ca], host: "192.168.1.20"), host: "192.168.1.20",
                                                          pinnedFingerprint: nil, additionalAnchors: [ca])
        guard case .hostMismatch(let info) = mismatch else { return XCTFail("\(mismatch)") }
        XCTAssertFalse(info.hostnameMatches)
        XCTAssertEqual(info.requestedHost, "192.168.1.20")
        // The correct name validates normally.
        let match = CertificateTrustEvaluator.evaluate(trust: Fixture.trust(for: [leaf, ca], host: "www.example.test"), host: "www.example.test",
                                                       pinnedFingerprint: nil, additionalAnchors: [ca])
        XCTAssertEqual(match, .trustedBySystem)
        // Self-signed with the wrong name: untrusted, and the mismatch is visible.
        let selfSigned = CertificateTrustEvaluator.evaluate(trust: Fixture.trust(for: [Fixture.certificate("cert-ss")], host: "other.test"),
                                                            host: "other.test", pinnedFingerprint: nil)
        guard case .untrusted(let ssInfo) = selfSigned else { return XCTFail("\(selfSigned)") }
        XCTAssertFalse(ssInfo.hostnameMatches)
    }

    func testWildcardHostnameMatching() {
        XCTAssertTrue(CertificateTrustEvaluator.matches(pattern: "*.direct.quickconnect.to", host: "myid.direct.quickconnect.to"))
        XCTAssertFalse(CertificateTrustEvaluator.matches(pattern: "*.quickconnect.to", host: "a.b.quickconnect.to"), "one label only")
        XCTAssertFalse(CertificateTrustEvaluator.matches(pattern: "*.example.com", host: "example.com"))
        XCTAssertTrue(CertificateTrustEvaluator.matches(pattern: "nas.example.com", host: "nas.example.com"))
    }

    func testEvaluatorRecordsFailurePerAuthority() {
        let evaluator = CertificateTrustEvaluator(pinnedFingerprint: nil)
        XCTAssertNil(evaluator.takeFailure(authority: "nas.test:5001"))
        evaluator.updatePin("aa:bb")
        XCTAssertEqual(evaluator.pin, "AA:BB")
    }
}

/// QuickConnect directory transport returning fixtures.
final class MockQuickConnectTransport: QuickConnectTransport, @unchecked Sendable {
    // Invariant: `hosts` is only touched while holding `lock`.
    private let lock = NSLock()
    private var hosts: [String] = []
    private let handler: @Sendable (URL, Data) throws -> Data

    init(handler: @escaping @Sendable (URL, Data) throws -> Data) {
        self.handler = handler
    }

    var requestedHosts: [String] { lock.withLock { hosts } }

    func postJSON(_ url: URL, body: Data, timeout: TimeInterval) async throws -> Data {
        lock.withLock { hosts.append(url.host() ?? "") }
        return try handler(url, body)
    }
}

/// Resolver whose relay route is only available as a fallback.
actor RelayFallbackResolver: ConnectionResolving {
    private(set) var fallbackRequests = 0

    func candidates(for profile: NASProfile) async throws -> [ConnectionCandidate] {
        [ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "10.0.0.5", port: 5001), route: .local, source: "lan")]
    }

    func fallbackCandidates(for profile: NASProfile) async -> [ConnectionCandidate] {
        fallbackRequests += 1
        return [ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "relay.example.test", port: 443), route: .relay, source: "relay")]
    }
}

/// Resolver that counts how often resolution happens.
actor CountingResolver: ConnectionResolving {
    private(set) var count = 0

    func candidates(for profile: NASProfile) async throws -> [ConnectionCandidate] {
        count += 1
        return [ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "nas.example.test", port: 5001), route: .directRemote, source: "test")]
    }
}
