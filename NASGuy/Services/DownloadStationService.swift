import Foundation

/// Result of a per-task action (pause, resume, delete).
struct TaskActionResult: Sendable, Equatable {
    var succeededIDs: [String]
    var failedIDs: [String]
}

/// Typed access to Download Station through the documented
/// `SYNO.DownloadStation.Task` / `SYNO.DownloadStation.Info` APIs.
///
/// NAS Guy only submits tasks the user provides to their own NAS. It never
/// searches for, suggests, or indexes content (BTSearch and RSS are not used).
struct DownloadStationService: Sendable {
    let caller: DSMCalling

    enum API {
        static let task = "SYNO.DownloadStation.Task"
        static let info = "SYNO.DownloadStation.Info"
        /// DSM 7's Download Station API. Its web interface adds torrent files
        /// through this; the older `Task.create` rejects them there.
        static let task2 = "SYNO.DownloadStation2.Task"
    }

    /// Largest torrent file accepted from disk.
    static let maximumTorrentSize: Int64 = 10 * 1024 * 1024

    // MARK: Listing

    func listTasks() async throws -> [DownloadTask] {
        let version = try await caller.negotiate(API.task, supported: 1...3)
        var tasks: [DownloadTask] = []
        var offset = 0
        let pageSize = 500
        repeat {
            var request = SynologyRequest(api: API.task, method: "list", version: version, context: .downloadStation, timeout: 20)
            request.add("offset", .int(Int64(offset)))
            request.add("limit", .int(Int64(pageSize)))
            request.add("additional", .string("detail,transfer,file"))
            let data = try await caller.call(request)
            let page = (data["tasks"]?.array ?? []).compactMap(DownloadStationService.task(from:))
            tasks.append(contentsOf: page)
            let total = data["total"]?.int ?? tasks.count
            offset += page.count
            if page.isEmpty || offset >= total { break }
        } while offset < 20_000
        return tasks
    }

    /// Maps a tolerant wire entry into a `DownloadTask`. Tasks without an ID are dropped.
    static func task(from entry: JSONValue) -> DownloadTask? {
        guard let id = entry["id"]?.nonEmptyString else { return nil }
        let detail = entry["additional"]?["detail"]
        let transfer = entry["additional"]?["transfer"]
        let uri = detail?["uri"]?.nonEmptyString
        let status = DownloadTaskStatus(wire: entry["status"])
        let rawStatus = entry["status"]?.string ?? "missing"
        if status == .unknown {
            DiagnosticJournal.note("downloads", .warning, "Unknown Download Station status value: \(rawStatus)")
        }
        let files: [DownloadTaskFile] = (entry["additional"]?["file"]?.array ?? []).compactMap { file in
            guard let name = file["filename"]?.nonEmptyString else { return nil }
            return DownloadTaskFile(name: name, size: file["size"]?.int64, downloaded: file["size_downloaded"]?.int64,
                                    priority: file["priority"]?.nonEmptyString)
        }
        return DownloadTask(
            id: id,
            title: entry["title"]?.nonEmptyString ?? "Untitled task",
            sourceType: DownloadSourceType(wire: entry["type"]?.string, uri: uri),
            status: status,
            rawStatus: rawStatus,
            size: entry["size"]?.int64.flatMap { $0 > 0 ? $0 : nil },
            downloaded: transfer?["size_downloaded"]?.int64,
            uploaded: transfer?["size_uploaded"]?.int64,
            downloadRate: transfer?["speed_download"]?.double,
            uploadRate: transfer?["speed_upload"]?.double,
            destination: detail?["destination"]?.nonEmptyString,
            createdAt: detail?["create_time"]?.date,
            startedAt: detail?["started_time"]?.date,
            completedAt: detail?["completed_time"]?.date,
            connectedPeers: detail?["connected_peers"]?.int,
            connectedSeeders: detail?["connected_seeders"]?.int,
            connectedLeechers: detail?["connected_leechers"]?.int,
            totalPeers: detail?["total_peers"]?.int,
            errorDetail: entry["status_extra"]?["error_detail"]?.nonEmptyString,
            files: files,
            uri: uri,
            totalPieces: detail?["total_pieces"]?.int.flatMap { $0 > 0 ? $0 : nil },
            downloadedPieces: transfer?["downloaded_pieces"]?.int,
            seedingSeconds: detail?.first("seedelapsed", "seed_elapsed")?.int
        )
    }

    // MARK: Creation

    /// Creates one task per link so a single bad link can't fail the batch,
    /// and so commas inside URLs are never misread as separators.
    func createTasks(links: [String], destination: String?) async -> [(link: String, error: DSMError?)] {
        var results: [(String, DSMError?)] = []
        for link in links {
            do {
                try await createTask(link: link, destination: destination)
                results.append((link, nil))
            } catch {
                results.append((link, error.asDSMError))
            }
        }
        return results
    }

    func createTask(link: String, destination: String?) async throws {
        let version = try await caller.negotiate(API.task, supported: 1...3)
        var request = SynologyRequest(api: API.task, method: "create", version: version, context: .downloadStation)
        request.add("uri", .string(link))
        if let destination = DownloadStationService.normalizedDestination(destination) {
            request.add("destination", .string(destination))
        }
        _ = try await caller.call(request)
        Log.downloads.info("Created a download task from a link")
    }

    /// Submits a `.torrent` file as a streamed multipart upload: through
    /// `SYNO.DownloadStation2.Task` when the NAS has it (DSM 7), otherwise
    /// through the older `SYNO.DownloadStation.Task`.
    func createTask(torrentFile: URL, destination: String?) async throws {
        let attributes = try? FileManager.default.attributesOfItem(atPath: torrentFile.path)
        guard let size = (attributes?[.size] as? NSNumber)?.int64Value, FileManager.default.isReadableFile(atPath: torrentFile.path) else {
            throw DSMError.localFileUnreadable(name: torrentFile.lastPathComponent)
        }
        guard size <= Self.maximumTorrentSize else {
            throw DSMError.malformedResponse(Self.torrentTooLarge)
        }
        if await caller.supports(API.task2) {
            do {
                try await createTaskV2(torrentFile: torrentFile, size: size, destination: destination)
                return
            } catch let error as DSMError where Self.wasNotAttempted(error) {
                // DSM refused the request before creating anything (an older
                // Download Station 2 build, say), so the older API is safe to try.
                Log.downloads.info("Download Station 2 refused the torrent; trying the older API")
            }
        }
        let version = try await caller.negotiate(API.task, supported: 1...3)
        var request = SynologyRequest(api: API.task, method: "create", version: version, context: .downloadStation, timeout: 60)
        if let destination = DownloadStationService.normalizedDestination(destination) {
            request.add("destination", .string(destination))
        }
        let part = MultipartBody.FilePart(fieldName: "file", filename: torrentFile.lastPathComponent,
                                          contentType: "application/x-bittorrent", fileURL: torrentFile, length: size)
        _ = try await caller.upload(request, file: part, progress: { _, _ in })
        Log.downloads.info("Created a download task from a torrent file")
    }

    /// The DSM 7 form, as Download Station's own web interface sends it: the
    /// file part is named in `file`, values are JSON, and `create_list=false`
    /// creates the task directly instead of asking which files to fetch.
    private func createTaskV2(torrentFile: URL, size: Int64, destination: String?) async throws {
        let version = try await caller.negotiate(API.task2, supported: 2...2)
        var target = DownloadStationService.normalizedDestination(destination)
        if target == nil { target = await defaultDestination() }
        var request = SynologyRequest(api: API.task2, method: "create", version: version, context: .downloadStation, timeout: 60)
        request.add("type", .rawJSON(JSONValue.quote("file")))
        request.add("file", .list(["torrent"]))
        request.add("destination", .rawJSON(JSONValue.quote(target ?? "")))
        request.add("create_list", .bool(false))
        request.add("size", .int(size))
        let part = MultipartBody.FilePart(fieldName: "torrent", filename: torrentFile.lastPathComponent,
                                          contentType: "application/x-bittorrent", fileURL: torrentFile, length: size)
        _ = try await caller.upload(request, file: part, progress: { _, _ in })
        Log.downloads.info("Created a download task from a torrent file (Download Station 2)")
    }

    static let torrentTooLarge = "Torrent file too large"

    /// Errors DSM returns before acting on a request: the API or version is
    /// missing, or a parameter was refused (codes 101, 114, 120).
    static func wasNotAttempted(_ error: DSMError) -> Bool {
        switch error {
        case .apiUnavailable, .unsupportedAPIVersion: true
        case .malformedResponse(let reason): reason == DSMErrorCodes.invalidParameter
        default: false
        }
    }

    /// Download Station expects share-relative destinations without a leading slash.
    static func normalizedDestination(_ destination: String?) -> String? {
        guard var value = destination?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        while value.hasPrefix("/") { value.removeFirst() }
        while value.hasSuffix("/") { value.removeLast() }
        return value.isEmpty ? nil : value
    }

    // MARK: Actions

    func pause(ids: [String]) async throws -> TaskActionResult {
        try await action("pause", ids: ids)
    }

    func resume(ids: [String]) async throws -> TaskActionResult {
        try await action("resume", ids: ids)
    }

    func delete(ids: [String]) async throws -> TaskActionResult {
        try await action("delete", ids: ids, extra: [RequestParameter(name: "force_complete", value: .bool(false))])
    }

    private func action(_ method: String, ids: [String], extra: [RequestParameter] = []) async throws -> TaskActionResult {
        guard !ids.isEmpty else { return TaskActionResult(succeededIDs: [], failedIDs: []) }
        let version = try await caller.negotiate(API.task, supported: 1...3)
        var request = SynologyRequest(api: API.task, method: method, version: version, context: .downloadStation)
        request.add("id", .commaList(ids))
        request.parameters.append(contentsOf: extra)
        let data = try await caller.call(request)
        return Self.actionResult(from: data, requested: ids)
    }

    /// Per-task results: `[{"id": "dbid_1", "error": 0}, …]`. Missing entries
    /// count as success because DSM omits them on some versions.
    static func actionResult(from data: JSONValue, requested: [String]) -> TaskActionResult {
        guard let entries = data.array else { return TaskActionResult(succeededIDs: requested, failedIDs: []) }
        var failed: [String] = []
        for entry in entries {
            if let id = entry["id"]?.string, let code = entry["error"]?.int, code != 0 { failed.append(id) }
        }
        return TaskActionResult(succeededIDs: requested.filter { !failed.contains($0) }, failedIDs: failed)
    }

    // MARK: Configuration

    func defaultDestination() async -> String? {
        guard let version = try? await caller.negotiate(API.info, supported: 1...2) else { return nil }
        let request = SynologyRequest(api: API.info, method: "getconfig", version: version, context: .downloadStation)
        guard let data = try? await caller.call(request) else { return nil }
        return data["default_destination"]?.nonEmptyString
    }

    /// Verifies Download Station answers for this account.
    func checkAvailability() async throws {
        let version = try await caller.negotiate(API.task, supported: 1...3)
        var request = SynologyRequest(api: API.task, method: "list", version: version, context: .downloadStation, timeout: 15)
        request.add("offset", .int(0))
        request.add("limit", .int(1))
        _ = try await caller.call(request)
    }
}
