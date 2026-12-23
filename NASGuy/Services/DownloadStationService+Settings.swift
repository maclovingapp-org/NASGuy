import Foundation

/// Download Station's own settings that NAS Guy can change.
struct DownloadServerSettings: Sendable, Equatable {
    /// Speed limits in KB/s; 0 means no limit.
    var torrentDownloadLimit = 0
    var torrentUploadLimit = 0
    var webDownloadLimit = 0
    /// Folder for new downloads, without a leading slash.
    var defaultDestination = ""
    /// Whether downloads only run in the hours set in DSM; nil when the NAS doesn't say.
    var usesSchedule: Bool?

    var hasLimits: Bool { torrentDownloadLimit > 0 || torrentUploadLimit > 0 || webDownloadLimit > 0 }
}

extension DownloadStationService {
    static let scheduleAPI = "SYNO.DownloadStation.Schedule"

    func serverSettings() async throws -> DownloadServerSettings {
        let version = try await caller.negotiate(API.info, supported: 1...2)
        let data = try await caller.call(SynologyRequest(api: API.info, method: "getconfig", version: version, context: .downloadStation))
        var settings = DownloadServerSettings(
            torrentDownloadLimit: data["bt_max_download"]?.int ?? 0,
            torrentUploadLimit: data["bt_max_upload"]?.int ?? 0,
            webDownloadLimit: data["http_max_download"]?.int ?? 0,
            defaultDestination: data["default_destination"]?.nonEmptyString ?? "")
        if let version = try? await caller.negotiate(Self.scheduleAPI, supported: 1...1),
           let schedule = try? await caller.call(SynologyRequest(api: Self.scheduleAPI, method: "getconfig", version: version, context: .downloadStation)) {
            settings.usesSchedule = schedule["enabled"]?.bool
        }
        return settings
    }

    /// Sends only what changed, so a setting made elsewhere meanwhile isn't undone.
    func save(_ settings: DownloadServerSettings, replacing old: DownloadServerSettings) async throws {
        let version = try await caller.negotiate(API.info, supported: 1...2)
        var request = SynologyRequest(api: API.info, method: "setserverconfig", version: version, context: .downloadStation)
        let plain = request.parameters.count
        func addLimit(_ name: String, _ value: Int, _ previous: Int) {
            if value != previous { request.add(name, .int(Int64(max(0, value)))) }
        }
        addLimit("bt_max_download", settings.torrentDownloadLimit, old.torrentDownloadLimit)
        addLimit("bt_max_upload", settings.torrentUploadLimit, old.torrentUploadLimit)
        addLimit("http_max_download", settings.webDownloadLimit, old.webDownloadLimit)
        addLimit("ftp_max_download", settings.webDownloadLimit, old.webDownloadLimit)
        if settings.defaultDestination != old.defaultDestination, let folder = Self.normalizedDestination(settings.defaultDestination) {
            request.add("default_destination", .string(folder))
        }
        if request.parameters.count > plain { _ = try await caller.call(request) }
        if let usesSchedule = settings.usesSchedule, usesSchedule != old.usesSchedule {
            let version = try await caller.negotiate(Self.scheduleAPI, supported: 1...1)
            var request = SynologyRequest(api: Self.scheduleAPI, method: "setconfig", version: version, context: .downloadStation)
            request.add("enabled", .bool(usesSchedule))
            _ = try await caller.call(request)
        }
    }

    /// Changes where tasks save their files.
    func setDestination(_ destination: String, ids: [String]) async throws -> TaskActionResult {
        guard !ids.isEmpty, let folder = Self.normalizedDestination(destination) else { return TaskActionResult(succeededIDs: [], failedIDs: ids) }
        let version = try await caller.negotiate(API.task, supported: 2...3)
        var request = SynologyRequest(api: API.task, method: "edit", version: version, context: .downloadStation)
        request.add("id", .commaList(ids))
        request.add("destination", .string(folder))
        return Self.actionResult(from: try await caller.call(request), requested: ids)
    }
}
