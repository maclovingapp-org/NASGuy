import CryptoKit
import Foundation
import Security

/// The result of evaluating a server's certificate for one connection.
enum TrustOutcome: Sendable, Equatable {
    /// macOS trusts the certificate for this host.
    case trustedBySystem
    /// The user explicitly pinned this exact certificate for this NAS.
    case trustedByPin
    /// macOS doesn't trust the certificate and there is no pin.
    case untrusted(CertificateInfo)
    /// A CA-issued certificate that doesn't name the requested host.
    case hostMismatch(CertificateInfo)
    /// A pin exists but the presented certificate differs.
    case changed(pinned: String, presented: CertificateInfo)

    var isTrusted: Bool {
        self == .trustedBySystem || self == .trustedByPin
    }

    var error: DSMError? {
        switch self {
        case .trustedBySystem, .trustedByPin: nil
        case .untrusted(let info): .untrustedCertificate(info)
        case .hostMismatch(let info): .hostMismatch(info)
        case .changed(let pinned, let info): .certificateChanged(pinnedFingerprint: pinned, presented: info)
        }
    }
}

/// URLSession delegate that applies normal system trust first and falls back
/// only to a certificate the user explicitly pinned for this NAS profile.
///
/// There is no "trust everything" mode: unpinned failures are recorded with
/// full certificate details so the UI can ask the user, and the connection is
/// cancelled. Validation is never weakened globally — each profile gets its
/// own session and evaluator.
///
/// `@unchecked Sendable` invariant: `pinnedFingerprint` and `failures` are
/// only accessed while holding `lock`.
final class CertificateTrustEvaluator: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var pinnedFingerprint: String?
    private var failures: [String: DSMError] = [:]

    init(pinnedFingerprint: String?) {
        self.pinnedFingerprint = pinnedFingerprint.map(Fingerprint.normalize)
    }

    var pin: String? { lock.withLock { pinnedFingerprint } }

    func updatePin(_ fingerprint: String?) {
        lock.withLock { pinnedFingerprint = fingerprint.map(Fingerprint.normalize) }
    }

    /// Returns (and clears) the trust failure recorded for `host:port`.
    func takeFailure(authority: String) -> DSMError? {
        lock.withLock { failures.removeValue(forKey: authority.lowercased()) }
    }

    private func record(_ error: DSMError, authority: String) {
        lock.withLock { failures[authority.lowercased()] = error }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        let host = challenge.protectionSpace.host
        let authority = "\(host):\(challenge.protectionSpace.port)"
        let outcome = CertificateTrustEvaluator.evaluate(trust: trust, host: host, pinnedFingerprint: pin)
        switch outcome {
        case .trustedBySystem:
            return (.performDefaultHandling, nil)
        case .trustedByPin:
            return (.useCredential, URLCredential(trust: trust))
        case .untrusted, .hostMismatch, .changed:
            if let error = outcome.error { record(error, authority: authority) }
            Log.network.notice("TLS trust evaluation failed for a NAS endpoint; connection cancelled")
            return (.cancelAuthenticationChallenge, nil)
        }
    }

    // MARK: Redirects

    /// Requests carry the password or the session in their body and headers, and a 307 or 308 repeats all
    /// of it at the new address. So a redirect is only followed to the same NAS, and never from HTTPS to HTTP.
    /// A refused one ends as the 3xx response it was.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let origin = response.url, let target = request.url, Self.mayFollowRedirect(from: origin, to: target) else {
            Log.network.notice("Refused a redirect away from the NAS")
            return nil
        }
        return request
    }

    static func mayFollowRedirect(from origin: URL, to target: URL) -> Bool {
        guard let from = origin.host()?.lowercased(), let to = target.host()?.lowercased(),
              target.scheme == "https" || (target.scheme == "http" && origin.scheme == "http") else { return false }
        if from == to { return true }
        // QuickConnect's relay moves between Synology's own servers, which macOS checks the certificates of.
        let relay = ".quickconnect.to"
        return origin.scheme == "https" && target.scheme == "https" && from.hasSuffix(relay) && to.hasSuffix(relay)
    }

    // MARK: Evaluation

    /// Pure evaluation logic, separated from the delegate for testing.
    /// `additionalAnchors` exists for tests (to model a publicly trusted CA);
    /// production passes nil and uses system trust only.
    static func evaluate(trust: SecTrust, host: String, pinnedFingerprint: String?,
                         additionalAnchors: [SecCertificate]? = nil) -> TrustOutcome {
        let sslPolicy = SecPolicyCreateSSL(true, host as CFString)
        SecTrustSetPolicies(trust, sslPolicy)
        if let additionalAnchors {
            SecTrustSetAnchorCertificates(trust, additionalAnchors as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, false)
        }
        if SecTrustEvaluateWithError(trust, nil) {
            return .trustedBySystem
        }
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
            return .untrusted(CertificateInfo(subject: "Unknown", issuer: "Unknown", validFrom: nil, validUntil: nil,
                                              sha256Fingerprint: "", requestedHost: host, hostnameMatches: false, isSelfSigned: false))
        }
        let info = describe(leaf, requestedHost: host)
        if let pinnedFingerprint {
            if Fingerprint.normalize(pinnedFingerprint) == info.sha256Fingerprint {
                return .trustedByPin
            }
            return .changed(pinned: Fingerprint.normalize(pinnedFingerprint), presented: info)
        }
        if !info.hostnameMatches, chainValidatesIgnoringHost(trust: trust, additionalAnchors: additionalAnchors) {
            return .hostMismatch(info)
        }
        return .untrusted(info)
    }

    /// Whether the chain is valid under the basic X.509 policy (i.e. only the
    /// hostname is wrong).
    private static func chainValidatesIgnoringHost(trust: SecTrust, additionalAnchors: [SecCertificate]?) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] else { return false }
        var basicTrust: SecTrust?
        guard SecTrustCreateWithCertificates(chain as CFArray, SecPolicyCreateBasicX509(), &basicTrust) == errSecSuccess,
              let basicTrust else { return false }
        if let additionalAnchors {
            SecTrustSetAnchorCertificates(basicTrust, additionalAnchors as CFArray)
            SecTrustSetAnchorCertificatesOnly(basicTrust, false)
        }
        return SecTrustEvaluateWithError(basicTrust, nil)
    }

    /// Extracts displayable details from a certificate.
    static func describe(_ certificate: SecCertificate, requestedHost: String) -> CertificateInfo {
        let der = SecCertificateCopyData(certificate) as Data
        let fingerprint = Fingerprint.hex(SHA256.hash(data: der))
        let subject = (SecCertificateCopySubjectSummary(certificate) as String?) ?? "Unknown"
        let issuer = issuerName(certificate) ?? "Unknown"
        let validFrom = SecCertificateCopyNotValidBeforeDate(certificate) as Date?
        let validUntil = SecCertificateCopyNotValidAfterDate(certificate) as Date?

        var selfSigned = false
        if let issuerSeq = SecCertificateCopyNormalizedIssuerSequence(certificate) as Data?,
           let subjectSeq = SecCertificateCopyNormalizedSubjectSequence(certificate) as Data? {
            selfSigned = issuerSeq == subjectSeq
        }

        return CertificateInfo(subject: subject, issuer: issuer, validFrom: validFrom, validUntil: validUntil,
                               sha256Fingerprint: fingerprint, requestedHost: requestedHost,
                               hostnameMatches: hostnameMatches(certificate, host: requestedHost, validFrom: validFrom, validUntil: validUntil),
                               isSelfSigned: selfSigned)
    }

    /// Checks whether the certificate names `host`, using its subject
    /// alternative names (falling back to the common name when there are
    /// none). Exact and single-label wildcard DNS matches are accepted; IP
    /// addresses must appear as IP entries. Evaluated independently of other
    /// TLS rules so an unrelated problem never masquerades as a name mismatch.
    static func hostnameMatches(_ certificate: SecCertificate, host: String, validFrom: Date? = nil, validUntil: Date? = nil) -> Bool {
        let target = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        let names = subjectAlternativeNames(certificate)
        let isIP = target.contains(":") || target.split(separator: ".").allSatisfy { Int($0) != nil }
        if isIP {
            return names.ips.contains { $0.lowercased() == target }
        }
        var dnsNames = names.dns
        if dnsNames.isEmpty, names.ips.isEmpty, let commonName = commonName(certificate) { dnsNames = [commonName] }
        return dnsNames.contains { matches(pattern: $0.lowercased(), host: target) }
    }

    static func matches(pattern: String, host: String) -> Bool {
        let pattern = pattern.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if pattern == host { return true }
        guard pattern.hasPrefix("*.") else { return false }
        let suffix = String(pattern.dropFirst(1)) // ".example.com"
        guard host.hasSuffix(suffix) else { return false }
        let label = host.dropLast(suffix.count)
        return !label.isEmpty && !label.contains(".")
    }

    private static func commonName(_ certificate: SecCertificate) -> String? {
        var name: CFString?
        guard SecCertificateCopyCommonName(certificate, &name) == errSecSuccess else { return nil }
        return name as String?
    }

    private static func subjectAlternativeNames(_ certificate: SecCertificate) -> (dns: [String], ips: [String]) {
        let keys = [kSecOIDSubjectAltName] as CFArray
        guard let values = SecCertificateCopyValues(certificate, keys, nil) as? [String: Any],
              let san = values[kSecOIDSubjectAltName as String] as? [String: Any],
              let entries = san[kSecPropertyKeyValue as String] as? [[String: Any]] else { return ([], []) }
        var dns: [String] = []
        var ips: [String] = []
        for entry in entries {
            let label = (entry[kSecPropertyKeyLabel as String] as? String ?? "").lowercased()
            guard let value = entry[kSecPropertyKeyValue as String] as? String else { continue }
            if label.contains("dns") { dns.append(value) } else if label.contains("ip") { ips.append(value) }
        }
        return (dns, ips)
    }

    private static func issuerName(_ certificate: SecCertificate) -> String? {
        let keys = [kSecOIDX509V1IssuerName] as CFArray
        guard let values = SecCertificateCopyValues(certificate, keys, nil) as? [String: Any],
              let issuer = values[kSecOIDX509V1IssuerName as String] as? [String: Any],
              let entries = issuer[kSecPropertyKeyValue as String] as? [[String: Any]] else { return nil }
        func value(for oid: CFString) -> String? {
            entries.first(where: { ($0[kSecPropertyKeyLabel as String] as? String) == oid as String })?[kSecPropertyKeyValue as String] as? String
        }
        let commonName = value(for: kSecOIDCommonName)
        let organization = value(for: kSecOIDOrganizationName)
        switch (commonName, organization) {
        case let (cn?, org?) where cn != org: return "\(cn) (\(org))"
        case let (cn?, _): return cn
        case let (nil, org?): return org
        default: return nil
        }
    }
}
