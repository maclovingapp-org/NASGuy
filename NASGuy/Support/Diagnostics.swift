import Foundation
import OSLog

/// Shared loggers. Every call site uses privacy-aware interpolation; secrets
/// (passwords, OTP codes, session IDs, SynoTokens, device tokens, share URLs)
/// are never passed to a logger at all.
enum Log {
    static let subsystem = "com.macloving.nasguy"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let network = Logger(subsystem: subsystem, category: "network")
    static let auth = Logger(subsystem: subsystem, category: "auth")
    static let connection = Logger(subsystem: subsystem, category: "connection")
    static let files = Logger(subsystem: subsystem, category: "files")
    static let transfers = Logger(subsystem: subsystem, category: "transfers")
    static let downloads = Logger(subsystem: subsystem, category: "downloads")
    static let system = Logger(subsystem: subsystem, category: "system")
    static let persistence = Logger(subsystem: subsystem, category: "persistence")
}

/// Session logging verbosity chosen in Settings. Applies to the in-memory
/// diagnostic journal only; it never enables secret logging.
enum DiagnosticLevel: String, CaseIterable, Identifiable, Sendable, Codable {
    case standard
    case verbose

    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: "Standard"
        case .verbose: "Verbose (this session)"
        }
    }
}

struct DiagnosticEvent: Sendable, Identifiable {
    enum Severity: String, Sendable { case debug, info, warning, error }

    let id = UUID()
    let date: Date
    let category: String
    let severity: Severity
    let message: String
}

/// A bounded in-memory journal of recent, already-sanitized events that can be
/// exported as redacted diagnostics. Nothing is written to disk until the user
/// explicitly exports.
actor DiagnosticJournal {
    static let shared = DiagnosticJournal()

    private var events: [DiagnosticEvent] = []
    private let capacity = 600
    private var level: DiagnosticLevel = .standard

    func setLevel(_ newLevel: DiagnosticLevel) { level = newLevel }

    func record(_ category: String, _ severity: DiagnosticEvent.Severity = .info, _ message: String) {
        if severity == .debug, level == .standard { return }
        events.append(DiagnosticEvent(date: .now, category: category, severity: severity, message: message))
        if events.count > capacity { events.removeFirst(events.count - capacity) }
    }

    func snapshot() -> [DiagnosticEvent] { events }

    func clear() { events.removeAll() }

    nonisolated static func note(_ category: String, _ severity: DiagnosticEvent.Severity = .info, _ message: String) {
        Task { await shared.record(category, severity, message) }
    }
}

/// Builds the redacted diagnostics report the user can export from Settings.
struct DiagnosticsReport: Sendable {
    struct ProfileSummary: Sendable {
        let method: String
        let usesHTTP: Bool
        let hasPin: Bool
        let hasDeviceToken: Bool
        let remembersPassword: Bool
    }

    var appVersion: String
    var osVersion: String
    var profiles: [ProfileSummary]
    var capabilityLines: [String]
    var settingsLines: [String]
    var events: [DiagnosticEvent]
    var redactor: Redactor

    func render() -> String {
        let formatter = ISO8601DateFormatter()
        var lines: [String] = []
        lines.append("NAS Guy diagnostics (redacted)")
        lines.append("Generated: \(formatter.string(from: .now))")
        lines.append("App version: \(appVersion)")
        lines.append("macOS: \(osVersion)")
        lines.append("")
        lines.append("Saved connections: \(profiles.count)")
        for (index, profile) in profiles.enumerated() {
            lines.append("  #\(index + 1): method=\(profile.method) http=\(profile.usesHTTP) pinned=\(profile.hasPin) trustedDevice=\(profile.hasDeviceToken) rememberPassword=\(profile.remembersPassword)")
        }
        lines.append("")
        lines.append("Capabilities:")
        lines.append(contentsOf: capabilityLines.map { "  " + $0 })
        lines.append("")
        lines.append("Settings:")
        lines.append(contentsOf: settingsLines.map { "  " + $0 })
        lines.append("")
        lines.append("Recent events:")
        for event in events {
            lines.append("  \(formatter.string(from: event.date)) [\(event.severity.rawValue)] \(event.category): \(event.message)")
        }
        return redactor.redact(lines.joined(separator: "\n")) + "\n"
    }
}
