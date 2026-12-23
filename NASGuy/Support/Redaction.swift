import Foundation

/// Removes sensitive material from text before it leaves the process as
/// exported diagnostics.
///
/// Redaction is layered:
/// 1. Values explicitly registered as sensitive (usernames, hostnames,
///    QuickConnect IDs, serial numbers) are replaced wherever they appear.
/// 2. Structural patterns are replaced regardless of registration: URLs,
///    query/form parameters that carry secrets, IPv4/IPv6 addresses, absolute
///    remote paths, e-mail addresses, and long token-like strings.
///
/// The redactor is intentionally aggressive; diagnostics exist to describe
/// what happened, not where or to whom.
struct Redactor: Sendable {
    private var sensitiveValues: [String: String] = [:]

    init() {}

    /// Registers a value that must never appear in exported text.
    mutating func register(_ value: String?, as label: String) {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), value.count >= 2 else { return }
        sensitiveValues[value] = label
    }

    func redact(_ text: String) -> String {
        var output = text
        // Longest first so a hostname is not partially replaced by a shorter username.
        for (value, label) in sensitiveValues.sorted(by: { $0.key.count > $1.key.count }) {
            output = output.replacingOccurrences(of: value, with: "<\(label)>", options: [.caseInsensitive])
        }
        for rule in Redactor.rules {
            output = rule.apply(to: output)
        }
        return output
    }

    private struct Rule: Sendable {
        let pattern: String
        let template: String

        func apply(to text: String) -> String {
            guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
            let range = NSRange(text.startIndex..., in: text)
            return expression.stringByReplacingMatches(in: text, range: range, withTemplate: template)
        }
    }

    private static let rules: [Rule] = [
        // Secret-bearing parameters in any key=value or "key": "value" form.
        Rule(pattern: #"(passwd|password|otp_code|_sid|sid|synotoken|SynoToken|device_id|did|account|username|token)(["']?\s*[:=]\s*["']?)[^\s&"',}]+"#,
             template: "$1$2<redacted>"),
        // Full URLs (share links, relay URLs, endpoints).
        Rule(pattern: #"[a-z][a-z0-9+.-]*://[^\s"'<>]+"#, template: "<url>"),
        // E-mail addresses.
        Rule(pattern: #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, template: "<email>"),
        // IPv4 addresses.
        Rule(pattern: #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, template: "<ip>"),
        // IPv6 addresses (at least three groups to avoid eating times like 12:30).
        Rule(pattern: #"\b(?:[0-9a-f]{1,4}:){3,7}[0-9a-f]{1,4}\b"#, template: "<ipv6>"),
        // Hostnames with a dotted domain.
        Rule(pattern: #"\b(?:[a-z0-9-]+\.)+(?:local|lan|home|me|to|com|net|org|io|de|uk|nl|fr|jp|tw|cn|info|biz|synology\.me|myds\.me|diskstation\.me)\b"#,
             template: "<host>"),
        // Absolute remote or local paths with at least one component.
        Rule(pattern: #"(?<![\w<])/(?:[^\s/"'<>]+/)*[^\s/"'<>]+"#, template: "<path>"),
        // Long opaque tokens.
        Rule(pattern: #"\b[A-Za-z0-9_\-]{28,}\b"#, template: "<token>"),
    ]
}

/// Convenience for describing a remote path at ordinary log levels without
/// revealing it: only the depth and extension are kept.
enum PathDescription {
    static func summary(_ path: String) -> String {
        let components = path.split(separator: "/")
        let ext = (path as NSString).pathExtension
        return "depth \(components.count)" + (ext.isEmpty ? "" : ", .\(ext)")
    }
}
