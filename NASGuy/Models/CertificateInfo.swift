import Foundation

/// Details of a server certificate that failed (or bypassed) system trust,
/// shown to the user before they decide whether to pin it.
struct CertificateInfo: Sendable, Hashable, Codable {
    var subject: String
    var issuer: String
    var validFrom: Date?
    var validUntil: Date?
    /// Uppercase colon-separated SHA-256 fingerprint of the leaf certificate.
    var sha256Fingerprint: String
    var requestedHost: String
    /// Whether the certificate names the requested host.
    var hostnameMatches: Bool
    var isSelfSigned: Bool

    var isExpired: Bool {
        guard let validUntil else { return false }
        return validUntil < .now
    }

    var isNotYetValid: Bool {
        guard let validFrom else { return false }
        return validFrom > .now
    }

    /// Fingerprint grouped into lines of eight bytes for display.
    var fingerprintLines: [String] {
        let bytes = sha256Fingerprint.split(separator: ":").map(String.init)
        return stride(from: 0, to: bytes.count, by: 8).map { bytes[$0..<min($0 + 8, bytes.count)].joined(separator: ":") }
    }
}

/// Normalizes fingerprints so pins compare reliably regardless of formatting.
enum Fingerprint {
    static func normalize(_ value: String) -> String {
        let hex = value.uppercased().filter { $0.isHexDigit }
        var pairs: [String] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            pairs.append(String(hex[index..<next]))
            index = next
        }
        return pairs.joined(separator: ":")
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}
