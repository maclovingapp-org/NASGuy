import Foundation

/// Capability-checked access to system information.
///
/// These surfaces vary more than File Station: several are internal DSM APIs
/// whose fields change between releases, and most require an administrator.
/// Every call queries only APIs the NAS advertises, uses the negotiated
/// version, and maps wire data tolerantly. Nothing is ever synthesized.
struct SystemInformationService: Sendable {
    let caller: DSMCalling

    enum API {
        static let coreSystem = "SYNO.Core.System"
        static let dsmInfo = "SYNO.DSM.Info"
        static let utilization = "SYNO.Core.System.Utilization"
        static let storage = "SYNO.Storage.CGI.Storage"
    }

    // MARK: Overview

    /// Administrator-level system information (`SYNO.Core.System`), falling
    /// back to `SYNO.DSM.Info`, which ordinary accounts can often read.
    func snapshot() async throws -> SystemSnapshot {
        var coreError: Error?
        if await caller.supports(API.coreSystem) {
            do {
                let version = try await caller.negotiate(API.coreSystem, supported: 1...3)
                let request = SynologyRequest(api: API.coreSystem, method: "info", version: version, context: .core, timeout: 15)
                return Self.snapshot(fromCore: try await caller.call(request))
            } catch {
                coreError = error
            }
        }
        if await caller.supports(API.dsmInfo) {
            let version = try await caller.negotiate(API.dsmInfo, supported: 1...2)
            let request = SynologyRequest(api: API.dsmInfo, method: "getinfo", version: version, context: .core, timeout: 15)
            return Self.snapshot(fromDSMInfo: try await caller.call(request))
        }
        throw coreError ?? DSMError.apiUnavailable("system information")
    }

    /// One pass for connection setup: the snapshot plus whether the
    /// administrator-level API answered (the same request `snapshot()` and
    /// `verifyAdministratorAccess()` would each send).
    func snapshotAndAccess() async -> (snapshot: SystemSnapshot?, isAdministrator: Bool) {
        if await caller.supports(API.coreSystem),
           let version = try? await caller.negotiate(API.coreSystem, supported: 1...3) {
            let request = SynologyRequest(api: API.coreSystem, method: "info", version: version, context: .core, timeout: 15)
            if let data = try? await caller.call(request) { return (Self.snapshot(fromCore: data), true) }
        }
        guard await caller.supports(API.dsmInfo),
              let version = try? await caller.negotiate(API.dsmInfo, supported: 1...2) else { return (nil, false) }
        let request = SynologyRequest(api: API.dsmInfo, method: "getinfo", version: version, context: .core, timeout: 15)
        return ((try? await caller.call(request)).map(Self.snapshot(fromDSMInfo:)), false)
    }

    /// Whether administrator-level system information is readable (used to
    /// verify power-control permission without touching power controls).
    func verifyAdministratorAccess() async -> Bool {
        guard await caller.supports(API.coreSystem),
              let version = try? await caller.negotiate(API.coreSystem, supported: 1...3) else { return false }
        let request = SynologyRequest(api: API.coreSystem, method: "info", version: version, context: .core, timeout: 15)
        return (try? await caller.call(request)) != nil
    }

    static func snapshot(fromCore data: JSONValue) -> SystemSnapshot {
        let firmware = data.first("firmware_ver", "version_string", "version")?.nonEmptyString
        let cpu = [data["cpu_vendor"]?.nonEmptyString, data["cpu_family"]?.nonEmptyString, data["cpu_series"]?.nonEmptyString]
            .compactMap { $0 }.joined(separator: " ")
        return SystemSnapshot(
            deviceName: data.first("server_name", "hostname", "sys_name")?.nonEmptyString,
            model: data["model"]?.nonEmptyString,
            dsmVersion: firmware,
            serial: data["serial"]?.nonEmptyString,
            uptime: parseUptime(data.first("up_time", "uptime")),
            temperature: data.first("sys_temp", "temperature")?.double,
            temperatureWarning: data.first("temperature_warning", "sys_tempwarn", "temperature_warn")?.bool,
            memoryBytes: data["ram_size"]?.int64.map { $0 * 1024 * 1024 },
            cpuDescription: cpu.isEmpty ? nil : cpu,
            source: "SYNO.Core.System"
        )
    }

    static func snapshot(fromDSMInfo data: JSONValue) -> SystemSnapshot {
        SystemSnapshot(
            deviceName: nil,
            model: data["model"]?.nonEmptyString,
            dsmVersion: data.first("version_string", "version")?.nonEmptyString,
            serial: data["serial"]?.nonEmptyString,
            uptime: parseUptime(data["uptime"]),
            temperature: data["temperature"]?.double,
            temperatureWarning: data["temperature_warn"]?.bool,
            memoryBytes: data["ram"]?.int64.map { $0 * 1024 * 1024 },
            cpuDescription: nil,
            source: "SYNO.DSM.Info"
        )
    }

    /// DSM reports uptime as seconds, or as `"H:MM:SS"` with unbounded hours,
    /// or occasionally `"D:HH:MM:SS"`.
    static func parseUptime(_ value: JSONValue?) -> TimeInterval? {
        guard let value else { return nil }
        if case .string(let text) = value, text.contains(":") {
            let parts = text.split(separator: ":").map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.allSatisfy({ $0 != nil }) else { return nil }
            let numbers = parts.compactMap { $0 }
            switch numbers.count {
            case 3: return numbers[0] * 3600 + numbers[1] * 60 + numbers[2]
            case 4: return numbers[0] * 86_400 + numbers[1] * 3600 + numbers[2] * 60 + numbers[3]
            default: return nil
            }
        }
        guard let seconds = value.double, seconds >= 0 else { return nil }
        return seconds
    }

    // MARK: Utilization

    func utilization() async throws -> UtilizationSample {
        let version = try await caller.negotiate(API.utilization, supported: 1...1)
        let request = SynologyRequest(api: API.utilization, method: "get", version: version, context: .core, timeout: 10)
        return Self.sample(from: try await caller.call(request), at: .now)
    }

    static func sample(from data: JSONValue, at date: Date) -> UtilizationSample {
        var cpu: Double?
        if let cpuData = data["cpu"] {
            let parts = [cpuData["user_load"]?.double, cpuData["system_load"]?.double, cpuData["other_load"]?.double].compactMap { $0 }
            if !parts.isEmpty { cpu = min(100, max(0, parts.reduce(0, +))) }
        }
        var memory: Double?
        var total: Int64?
        var used: Int64?
        if let memoryData = data["memory"] {
            if let totalKB = memoryData["total_real"]?.int64, totalKB > 0 {
                total = totalKB * 1024
                if let availableKB = memoryData["avail_real"]?.int64 {
                    // DSM counts buffers/cache as available; real_usage matches DSM's own gauge.
                    used = max(0, totalKB - availableKB) * 1024
                }
            }
            if let realUsage = memoryData["real_usage"]?.double {
                memory = min(100, max(0, realUsage))
            } else if let total, let used, total > 0 {
                memory = Double(used) / Double(total) * 100
            }
        }
        // DSM adds a "total" entry across the network interfaces.
        let network = data["network"]?.array?.first { $0["device"]?.string == "total" }
        let disk = data["disk"]?["total"]
        return UtilizationSample(date: date, cpu: cpu, memory: memory, memoryTotalBytes: total, memoryUsedBytes: used,
                                 networkReceive: network?["rx"]?.double, networkSend: network?["tx"]?.double,
                                 diskRead: disk?["read_byte"]?.double, diskWrite: disk?["write_byte"]?.double)
    }

    // MARK: Storage

    func storage() async throws -> StorageSnapshot {
        let version = try await caller.negotiate(API.storage, supported: 1...1)
        let request = SynologyRequest(api: API.storage, method: "load_info", version: version, context: .core, timeout: 20)
        return Self.storage(from: try await caller.call(request))
    }

    static func storage(from data: JSONValue) -> StorageSnapshot {
        let disks: [Disk] = (data["disks"]?.array ?? []).enumerated().compactMap { index, entry in
            let id = entry["id"]?.nonEmptyString ?? "disk-\(index)"
            // Prefer the most specific status: SMART, then overview, then status.
            let statuses = [entry["smart_status"]?.nonEmptyString, entry["overview_status"]?.nonEmptyString, entry["status"]?.nonEmptyString]
            // Unrecognized or missing statuses never count as healthy.
            let known = statuses.compactMap { $0 }.map(HealthState.fromStorageStatus).filter { $0 != .unknown }
            let health: HealthState = known.isEmpty ? .unknown : HealthState.combine(known)
            return Disk(
                id: id,
                name: entry.first("longName", "name")?.nonEmptyString ?? "Drive \(index + 1)",
                model: entry["model"]?.nonEmptyString?.trimmingCharacters(in: .whitespaces),
                vendor: entry["vendor"]?.nonEmptyString?.trimmingCharacters(in: .whitespaces),
                sizeBytes: entry.first("size_total", "total_size")?.int64,
                temperature: entry["temp"]?.double.flatMap { $0 > 0 ? $0 : nil },
                health: health,
                rawStatus: entry["status"]?.nonEmptyString,
                smartStatus: entry["smart_status"]?.nonEmptyString,
                isSSD: entry["isSsd"]?.bool,
                slot: entry["num_id"]?.string,
                poolID: entry["used_by"]?.nonEmptyString
            )
        }
        let pools: [StoragePool] = (data.first("storagePools", "storage_pools")?.array ?? []).enumerated().compactMap { index, entry in
            let id = entry["id"]?.nonEmptyString ?? "pool-\(index)"
            let number = entry["num_id"]?.int ?? index + 1
            return StoragePool(
                id: id,
                name: entry["display_name"]?.nonEmptyString ?? "Storage Pool \(number)",
                raidType: entry.first("raidType", "device_type")?.nonEmptyString,
                health: HealthState.fromStorageStatus(entry["status"]?.nonEmptyString),
                rawStatus: entry["status"]?.nonEmptyString,
                totalBytes: entry["size"]?["total"]?.int64,
                usedBytes: entry["size"]?["used"]?.int64,
                diskIDs: entry["disks"]?.array?.compactMap(\.nonEmptyString) ?? []
            )
        }
        let volumes: [StorageVolume] = (data["volumes"]?.array ?? []).enumerated().compactMap { index, entry in
            let id = entry["id"]?.nonEmptyString ?? "volume-\(index)"
            let path = entry["vol_path"]?.nonEmptyString
            let number = entry["num_id"]?.int
            let fallbackName = path.map { "Volume " + $0.replacingOccurrences(of: "/volume", with: "") } ?? "Volume \(index + 1)"
            return StorageVolume(
                id: id,
                name: entry["display_name"]?.nonEmptyString ?? number.map { "Volume \($0)" } ?? fallbackName,
                path: path,
                fileSystem: entry["fs_type"]?.nonEmptyString,
                health: HealthState.fromStorageStatus(entry["status"]?.nonEmptyString),
                rawStatus: entry["status"]?.nonEmptyString,
                totalBytes: entry["size"]?["total"]?.int64,
                usedBytes: entry["size"]?["used"]?.int64,
                poolID: entry["pool_path"]?.nonEmptyString
            )
        }
        return StorageSnapshot(pools: pools, volumes: volumes, disks: disks)
    }
}
