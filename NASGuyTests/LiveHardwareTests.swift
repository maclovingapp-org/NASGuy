import XCTest
@testable import NASGuy

/// Opt-in checks against a real Synology NAS on the local network. They
/// never send credentials: only the unauthenticated `SYNO.API.Info`
/// discovery, over the real `URLSession` transport and certificate
/// evaluator.
///
/// Run with: TEST_RUNNER_NASGUY_LIVE_HOST=192.168.1.20 xcodebuild test …
final class LiveHardwareTests: XCTestCase {
    private var host: String? { ProcessInfo.processInfo.environment["NASGUY_LIVE_HOST"] }
    private var port: Int { Int(ProcessInfo.processInfo.environment["NASGUY_LIVE_PORT"] ?? "") ?? 5001 }

    func testLiveTLSTrustPinningAndDiscovery() async throws {
        guard let host else { throw XCTSkip("Set NASGUY_LIVE_HOST to run live hardware checks") }
        let endpoint = Endpoint(scheme: "https", host: host, port: port)

        // 1. System trust alone: a NAS with its default certificate is untrusted,
        //    and NAS Guy reports the certificate instead of connecting.
        let unpinned = URLSessionTransport(trust: CertificateTrustEvaluator(pinnedFingerprint: nil))
        defer { unpinned.invalidate() }
        var presented: CertificateInfo?
        do {
            try await DSMAPIClient.probe(endpoint: endpoint, transport: unpinned, timeout: 8)
            // A NAS with a publicly trusted certificate for this name would pass here.
        } catch let error as DSMError {
            switch error {
            case .untrustedCertificate(let info), .hostMismatch(let info):
                presented = info
            default:
                throw error
            }
        }

        // 2. Pinning exactly that certificate allows the connection.
        let pinned = URLSessionTransport(trust: CertificateTrustEvaluator(pinnedFingerprint: presented?.sha256Fingerprint))
        defer { pinned.invalidate() }
        try await DSMAPIClient.probe(endpoint: endpoint, transport: pinned, timeout: 8)

        // 3. A wrong pin is refused as a changed certificate.
        if presented != nil {
            let wrong = URLSessionTransport(trust: CertificateTrustEvaluator(pinnedFingerprint: String(repeating: "00:", count: 31) + "00"))
            defer { wrong.invalidate() }
            do {
                try await DSMAPIClient.probe(endpoint: endpoint, transport: wrong, timeout: 8)
                XCTFail("a different pinned certificate must block the connection")
            } catch let error as DSMError {
                guard case .certificateChanged = error else { return XCTFail("\(error)") }
            }
        }

        // 4. Real API discovery parses and negotiates.
        let client = DSMAPIClient(endpoint: endpoint, transport: pinned)
        let catalog = try await client.discover()
        XCTAssertTrue(catalog.contains("SYNO.API.Auth"))
        XCTAssertEqual(try catalog.negotiate("SYNO.API.Auth", supported: AuthenticationService.supportedVersions) >= 6, true)
        XCTAssertNotNil(catalog.descriptor(for: FileStationService.API.list))
        print("LIVE: certificate subject=\(presented?.subject ?? "system-trusted") selfSigned=\(presented?.isSelfSigned ?? false) apis=\(catalog.count)")
    }
}
