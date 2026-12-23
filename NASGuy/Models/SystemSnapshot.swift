import Foundation

/// Device identity and status. Every field is optional because DSM exposes
/// different subsets depending on version and account permission.
struct SystemSnapshot: Sendable, Equatable {
    var deviceName: String?
    var model: String?
    var dsmVersion: String?
    var serial: String?
    var uptime: TimeInterval?
    var temperature: Double?
    var temperatureWarning: Bool?
    var memoryBytes: Int64?
    var cpuDescription: String?
    /// Which API provided the data, for diagnostics.
    var source: String

    static let empty = SystemSnapshot(source: "none")

    var temperatureHealth: HealthState? {
        if temperatureWarning == true { return .attention }
        guard let temperature else { return nil }
        if temperature >= 70 { return .critical }
        if temperature >= 60 { return .attention }
        return .healthy
    }

    /// The serial with all but the last four characters masked.
    var maskedSerial: String? {
        guard let serial, serial.count > 4 else { return serial }
        return String(repeating: "•", count: serial.count - 4) + serial.suffix(4)
    }
}

/// One CPU/memory reading kept in the rolling in-memory history.
struct UtilizationSample: Identifiable, Sendable, Equatable {
    var id: Date { date }
    var date: Date
    /// Total CPU load, 0–100.
    var cpu: Double?
    /// Memory in use, 0–100.
    var memory: Double?
    var memoryTotalBytes: Int64?
    var memoryUsedBytes: Int64?
    /// Bytes per second, when the NAS reports them.
    var networkReceive: Double?
    var networkSend: Double?
    var diskRead: Double?
    var diskWrite: Double?
}

/// Overall NAS state for the System header. When information is incomplete
/// the state says so instead of claiming health.
struct OverallHealth: Sendable, Equatable {
    var state: HealthState
    var isInference: Bool
    var headline: String
    var details: [String]

    static func evaluate(system: SystemSnapshot?, storage: StorageSnapshot?, storageAvailable: Bool) -> OverallHealth {
        var states: [HealthState] = []
        var details: [String] = []
        var missing = false

        if let storage, !(storage.pools.isEmpty && storage.volumes.isEmpty && storage.disks.isEmpty) {
            states.append(storage.health)
            for volume in storage.volumes where (volume.capacityHealth ?? .healthy) > .healthy {
                details.append("\(volume.name) is \(Format.percent(volume.utilization)) full.")
            }
            for volume in storage.volumes where volume.health > .healthy && volume.health != .unknown {
                details.append(volume.health == .critical ? "\(volume.name) reports a critical problem." : "\(volume.name) needs attention.")
            }
            for pool in storage.pools where pool.health > .healthy && pool.health != .unknown {
                details.append(pool.health == .critical ? "\(pool.name) reports a critical problem." : "\(pool.name) needs attention.")
            }
            for disk in storage.disks where disk.health > .healthy && disk.health != .unknown {
                details.append(disk.health == .critical ? "\(disk.name) is failing." : "\(disk.name) needs attention.")
            }
            if storage.disks.contains(where: { $0.health == .unknown }) { missing = true }
        } else {
            missing = true
        }

        if let temperatureHealth = system?.temperatureHealth {
            states.append(temperatureHealth)
            if temperatureHealth > .healthy { details.append("The system temperature is \(Format.temperature(system?.temperature)).") }
        } else {
            missing = true
        }

        let worst = states.max() ?? .unknown
        switch worst {
        case .critical:
            return OverallHealth(state: .critical, isInference: false, headline: "This NAS needs attention now.", details: details)
        case .attention:
            return OverallHealth(state: .attention, isInference: false, headline: "This NAS needs a little attention.", details: details)
        case .healthy where !missing:
            return OverallHealth(state: .healthy, isInference: false, headline: "Everything looks healthy.", details: details)
        case .healthy:
            return OverallHealth(state: .healthy, isInference: true,
                                 headline: "No problems reported.",
                                 details: [storageAvailable ? "Some health details aren’t available, so this is based on partial information." : "Storage health isn’t available to this account, so this is based on partial information."])
        case .unknown:
            return OverallHealth(state: .unknown, isInference: true, headline: "Health information isn’t available.",
                                 details: ["This account can’t read storage or temperature details."])
        }
    }
}
