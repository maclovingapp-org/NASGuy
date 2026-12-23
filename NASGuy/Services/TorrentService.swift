import Foundation

/// The torrent detail APIs of DSM 7's Download Station (`SYNO.DownloadStation2.Task.BT*`),
/// which its own web interface uses for a task's files, trackers, peers and
/// settings. Synology doesn't document them; field names vary between releases,
/// so responses are read leniently.
///
/// Download Station only answers the file, tracker and peer lists while a task
/// is downloading or seeding; for other tasks they fail with code 1913, which
/// surfaces as `TorrentService.inactive`.
struct TorrentService: Sendable {
    let caller: DSMCalling

    enum API {
        static let bt = "SYNO.DownloadStation2.Task.BT"
        static let file = "SYNO.DownloadStation2.Task.BT.File"
        static let tracker = "SYNO.DownloadStation2.Task.BT.Tracker"
        static let peer = "SYNO.DownloadStation2.Task.BT.Peer"
        static let source = "SYNO.DownloadStation2.Task.Source"
    }

    /// The error DSM returns when a task isn't downloading or seeding.
    static let inactiveCode = 1913

    static func isInactive(_ error: Error) -> Bool {
        if case .server(code: inactiveCode, api: _) = error.asDSMError { return true }
        return false
    }

    func isAvailable() async -> Bool {
        await caller.supports(API.file)
    }

    private func request(_ api: String, _ method: String, taskID: String) async throws -> SynologyRequest {
        let version = try await caller.negotiate(api, supported: 1...2)
        var request = SynologyRequest(api: api, method: method, version: version, context: .downloadStation, timeout: 20)
        request.add("task_id", .string(taskID))
        return request
    }

    // MARK: Files

    /// Every file of a torrent, fetched in pages of 500.
    func files(taskID: String) async throws -> [TorrentFile] {
        var files: [TorrentFile] = []
        var offset = 0
        repeat {
            var request = try await request(API.file, "list", taskID: taskID)
            request.add("offset", .int(Int64(offset)))
            request.add("limit", .int(500))
            let data = try await caller.call(request)
            let page = (data.first("items", "files")?.array ?? []).enumerated().compactMap { position, entry in
                Self.file(from: entry, fallbackIndex: offset + position)
            }
            files.append(contentsOf: page)
            let total = data["total"]?.int ?? files.count
            offset += page.count
            if page.isEmpty || offset >= total { break }
        } while offset < 100_000
        return files
    }

    static func file(from entry: JSONValue, fallbackIndex: Int) -> TorrentFile? {
        guard let name = entry.first("name", "filename")?.nonEmptyString else { return nil }
        let rawPriority = entry["priority"]?.string
        return TorrentFile(index: entry["index"]?.int ?? fallbackIndex, name: name,
                           size: entry["size"]?.int64, downloaded: entry["size_downloaded"]?.int64,
                           priority: TorrentFilePriority(wire: rawPriority),
                           wanted: entry["wanted"]?.bool ?? (rawPriority?.lowercased() != "skip"))
    }

    /// Marks files as wanted or skipped and/or sets their priority, in one call.
    func setFiles(taskID: String, indexes: [Int], wanted: Bool? = nil, priority: TorrentFilePriority? = nil) async throws {
        guard !indexes.isEmpty, wanted != nil || priority != nil else { return }
        var request = try await request(API.file, "set", taskID: taskID)
        request.add("index", .rawJSON("[" + indexes.map(String.init).joined(separator: ",") + "]"))
        if let wanted { request.add("wanted", .bool(wanted)) }
        if let priority { request.add("priority", .string(priority.rawValue)) }
        _ = try await caller.call(request)
    }

    // MARK: Trackers

    func trackers(taskID: String) async throws -> [TorrentTracker] {
        var request = try await request(API.tracker, "list", taskID: taskID)
        request.add("offset", .int(0))
        request.add("limit", .int(-1))
        let data = try await caller.call(request)
        return (data.first("items", "trackers")?.array ?? []).compactMap(Self.tracker(from:))
    }

    static func tracker(from entry: JSONValue) -> TorrentTracker? {
        guard let url = entry["url"]?.nonEmptyString else { return nil }
        return TorrentTracker(url: url,
                              status: entry.first("status", "lastAnnounceResult")?.nonEmptyString,
                              nextUpdate: entry.first("update_timer", "next_update", "update", "nextAnnounceTime")?.int,
                              seeds: entry.first("seeds", "seeders", "seederCount")?.int.flatMap { $0 >= 0 ? $0 : nil },
                              peers: entry.first("peers", "leechers", "leecherCount")?.int.flatMap { $0 >= 0 ? $0 : nil })
    }

    func addTrackers(taskID: String, urls: [String]) async throws {
        guard !urls.isEmpty else { return }
        var request = try await request(API.tracker, "add", taskID: taskID)
        request.add("tracker", .list(urls))
        _ = try await caller.call(request)
    }

    func removeTrackers(taskID: String, urls: [String]) async throws {
        guard !urls.isEmpty else { return }
        var request = try await request(API.tracker, "delete", taskID: taskID)
        request.add("tracker", .list(urls))
        _ = try await caller.call(request)
    }

    // MARK: Peers

    func peers(taskID: String) async throws -> [TorrentPeer] {
        var request = try await request(API.peer, "list", taskID: taskID)
        request.add("offset", .int(0))
        request.add("limit", .int(-1))
        let data = try await caller.call(request)
        return (data.first("items", "peers")?.array ?? []).compactMap(Self.peer(from:))
    }

    static func peer(from entry: JSONValue) -> TorrentPeer? {
        guard let address = entry.first("address", "ip")?.nonEmptyString else { return nil }
        var progress = entry["progress"]?.double
        if let value = progress, value > 1 { progress = value / 100 }
        return TorrentPeer(address: address, client: entry.first("client", "agent")?.nonEmptyString, progress: progress,
                           downloadRate: entry["speed_download"]?.double, uploadRate: entry["speed_upload"]?.double)
    }

    // MARK: Settings

    func settings(taskID: String) async throws -> TorrentSettings {
        let data = try await caller.call(try await request(API.bt, "get", taskID: taskID))
        let values = data["task"] ?? data
        return TorrentSettings(maxDownloadRate: values["max_download_rate"]?.int, maxUploadRate: values["max_upload_rate"]?.int,
                               maxPeers: values["max_peers"]?.int, seedingRatio: values["seeding_ratio"]?.int,
                               seedingMinutes: values["seeding_interval"]?.int, destination: values["destination"]?.nonEmptyString)
    }

    /// Saves the limits and seeding goals. Destination changes go through Task.edit, not here.
    func save(_ settings: TorrentSettings, taskID: String) async throws {
        var request = try await request(API.bt, "set", taskID: taskID)
        if let value = settings.maxDownloadRate { request.add("max_download_rate", .int(Int64(max(0, value)))) }
        if let value = settings.maxUploadRate { request.add("max_upload_rate", .int(Int64(max(0, value)))) }
        if let value = settings.maxPeers { request.add("max_peers", .int(Int64(max(0, value)))) }
        if let value = settings.seedingRatio { request.add("seeding_ratio", .int(Int64(max(0, value)))) }
        if let value = settings.seedingMinutes { request.add("seeding_interval", .int(Int64(max(0, value)))) }
        _ = try await caller.call(request)
    }

    // MARK: Identity

    /// The info hash and magnet link: read from the task's magnet link when it
    /// was added from one, otherwise computed from the `.torrent` file the NAS keeps.
    func identity(taskID: String, uri: String?) async throws -> TorrentIdentity? {
        if let uri, let identity = TorrentIdentityReader.identity(magnet: uri) { return identity }
        guard await caller.supports(API.source) else { return nil }
        let version = try await caller.negotiate(API.source, supported: 1...2)
        var request = SynologyRequest(api: API.source, method: "download", version: version, context: .downloadStation, timeout: 30)
        request.add("id", .string(taskID))
        let file = FileManager.default.temporaryDirectory.appending(path: "nasguy-torrent-\(UUID().uuidString).torrent")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await caller.download(request, into: file, progress: { _, _ in })
        let data = try Data(contentsOf: file)
        guard data.count <= DownloadStationService.maximumTorrentSize else { return nil }
        return TorrentIdentityReader.identity(torrent: data)
    }
}
