import Foundation

/// A storage pool (RAID group) as reported by DSM.
struct StoragePool: Identifiable, Sendable, Hashable {
    var id: String
    var name: String
    var raidType: String?
    var health: HealthState
    var rawStatus: String?
    var totalBytes: Int64?
    var usedBytes: Int64?
    var diskIDs: [String]

    var utilization: Double? {
        guard let totalBytes, totalBytes > 0, let usedBytes else { return nil }
        return min(1, Double(usedBytes) / Double(totalBytes))
    }

    /// Human-readable RAID type ("SHR, 1-disk fault tolerance", "RAID 5").
    var raidDescription: String? {
        guard let raidType, !raidType.isEmpty else { return nil }
        let lower = raidType.lowercased()
        if lower.hasPrefix("shr") {
            if lower.contains("without") || lower.contains("no_disk") { return "SHR, no fault tolerance" }
            if lower.contains("2_disk") || lower == "shr_2" || lower == "shr2" { return "SHR-2, 2-disk fault tolerance" }
            if lower.contains("1_disk") { return "SHR, 1-disk fault tolerance" }
            return "SHR"
        }
        if lower.hasPrefix("raid") {
            let level = lower.replacingOccurrences(of: "raid_", with: "").replacingOccurrences(of: "raid", with: "")
            return level.isEmpty ? "RAID" : "RAID \(level.uppercased().replacingOccurrences(of: "_", with: " "))"
        }
        switch lower {
        case "basic": return "Basic"
        case "jbod": return "JBOD"
        default: return raidType.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

/// Aggregated storage information for the System section.
struct StorageSnapshot: Sendable, Equatable {
    var pools: [StoragePool]
    var volumes: [StorageVolume]
    var disks: [Disk]

    static let empty = StorageSnapshot(pools: [], volumes: [], disks: [])

    var totalBytes: Int64? {
        let values = volumes.compactMap(\.totalBytes)
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    var usedBytes: Int64? {
        let values = volumes.compactMap(\.usedBytes)
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    /// Health rolled up from every storage element. Missing data contributes
    /// `.unknown`, so a partial report never reads as healthy.
    var health: HealthState {
        let states = pools.map(\.health) + volumes.map(\.health) + disks.map(\.health) + volumes.compactMap(\.capacityHealth)
        guard !states.isEmpty else { return .unknown }
        return HealthState.combine(states)
    }

    var diskHealthCounts: [HealthState: Int] {
        Dictionary(grouping: disks, by: \.health).mapValues(\.count)
    }
}
