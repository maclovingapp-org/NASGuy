import Foundation

/// Health vocabulary used for pools, volumes, disks, and the overall NAS.
/// Missing information is `.unknown` — never `.healthy`.
enum HealthState: Int, Sendable, Hashable, Comparable {
    case healthy = 0
    case unknown = 1
    case attention = 2
    case critical = 3

    static func < (lhs: HealthState, rhs: HealthState) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .healthy: "Healthy"
        case .attention: "Attention"
        case .critical: "Critical"
        case .unknown: "Unknown"
        }
    }

    var symbol: String {
        switch self {
        case .healthy: "checkmark.circle.fill"
        case .attention: "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        case .unknown: "questionmark.circle"
        }
    }

    /// Maps DSM storage status strings (pool, volume, disk, SMART) to health.
    /// Unrecognized values become `.unknown` rather than being guessed.
    static func fromStorageStatus(_ raw: String?) -> HealthState {
        guard let raw = raw?.lowercased().trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return .unknown }
        switch raw {
        case "normal", "healthy", "safe", "good", "initialized", "ok", "background_parity_consistency_check":
            return .healthy
        case "warning", "attention", "degrade", "degraded", "repairing", "expanding", "migrating", "abnormal",
             "sb_days_left_warning", "not_initialized", "unc", "data_scrubbing", "resyncing", "parity_checking":
            return .attention
        case "crashed", "crash", "failing", "fail", "failed", "damage", "damaged", "critical", "broken",
             "sb_days_left_critical", "system_partition_failed", "unusable":
            return .critical
        default:
            if raw.contains("crash") || raw.contains("fail") || raw.contains("damage") { return .critical }
            if raw.contains("warn") || raw.contains("degrad") || raw.contains("repair") { return .attention }
            return .unknown
        }
    }

    /// Worst-of combination used to roll disk/volume states up.
    static func combine(_ states: [HealthState]) -> HealthState {
        states.max() ?? .unknown
    }
}

/// A physical disk in the NAS.
struct Disk: Identifiable, Sendable, Hashable {
    var id: String
    var name: String
    var model: String?
    var vendor: String?
    var sizeBytes: Int64?
    var temperature: Double?
    var health: HealthState
    /// Raw overall status for diagnostics.
    var rawStatus: String?
    var smartStatus: String?
    var isSSD: Bool?
    var slot: String?
    var poolID: String?

    var displayModel: String? {
        [vendor, model].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ").nilIfEmpty
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
