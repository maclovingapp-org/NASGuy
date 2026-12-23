import Foundation

/// A DSM volume (`/volume1`).
struct StorageVolume: Identifiable, Sendable, Hashable {
    var id: String
    var name: String
    var path: String?
    var fileSystem: String?
    var health: HealthState
    var rawStatus: String?
    var totalBytes: Int64?
    var usedBytes: Int64?
    var poolID: String?

    var availableBytes: Int64? {
        guard let totalBytes, let usedBytes else { return nil }
        return max(0, totalBytes - usedBytes)
    }

    var utilization: Double? {
        guard let totalBytes, totalBytes > 0, let usedBytes else { return nil }
        return min(1, Double(usedBytes) / Double(totalBytes))
    }

    /// Nearly full volumes need attention even when the status is normal.
    var capacityHealth: HealthState? {
        guard let utilization else { return nil }
        if utilization >= 0.95 { return .critical }
        if utilization >= 0.85 { return .attention }
        return .healthy
    }
}
