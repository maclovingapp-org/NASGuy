import Foundation

/// A page of File Station results.
struct FileListPage: Sendable, Equatable {
    var items: [RemoteFile]
    var total: Int
    var offset: Int
}

/// Server-side background task progress (copy/move/delete/search).
struct BackgroundTaskStatus: Sendable, Equatable {
    var finished: Bool
    var progress: Double?
    var processedBytes: Int64?
    var totalBytes: Int64?
    var processedItems: Int?
    var totalItems: Int?
    /// Items DSM reported as failed while the task continued (partial failure).
    var failedPaths: [String] = []
}

/// Which entries a folder listing should include; used to page folders
/// before files so "folders first" stays correct with server-side sorting.
enum FileTypeFilter: String, Sendable {
    case all
    case directories = "dir"
    case files = "file"
}

/// Typed access to the File Station APIs. Every call negotiates its version
/// against the connected NAS's catalog.
struct FileStationService: Sendable {
    let caller: DSMCalling

    // Only fields the UI shows; each one costs DSM work per listed item.
    static let additional = ["size", "owner", "time", "perm", "type"]

    enum API {
        static let list = "SYNO.FileStation.List"
        static let createFolder = "SYNO.FileStation.CreateFolder"
        static let rename = "SYNO.FileStation.Rename"
        static let copyMove = "SYNO.FileStation.CopyMove"
        static let delete = "SYNO.FileStation.Delete"
        static let search = "SYNO.FileStation.Search"
        static let sharing = "SYNO.FileStation.Sharing"
        static let upload = "SYNO.FileStation.Upload"
        static let download = "SYNO.FileStation.Download"
        static let thumb = "SYNO.FileStation.Thumb"
        static let compress = "SYNO.FileStation.Compress"
        static let extract = "SYNO.FileStation.Extract"
        static let dirSize = "SYNO.FileStation.DirSize"
    }

    // MARK: Parameters

    /// Multi-path parameters are JSON arrays from version 2; version 1 uses
    /// the escaped comma form.
    static func paths(_ paths: [String], version: Int) -> ParamValue {
        version >= 2 ? .list(paths) : .commaList(paths)
    }

    // MARK: Listing

    func listShares(offset: Int, limit: Int, sort: FileSort) async throws -> FileListPage {
        let version = try await caller.negotiate(API.list, supported: 1...2)
        var request = SynologyRequest(api: API.list, method: "list_share", version: version, context: .fileStation)
        request.add("offset", .int(Int64(offset)))
        request.add("limit", .int(Int64(limit)))
        request.add("sort_by", .string(sort.field.shareServerValue))
        request.add("sort_direction", .string(sort.ascending ? "asc" : "desc"))
        request.add("additional", .list(Self.additional + ["volume_status"]))
        let data = try await caller.call(request)
        let items = (data["shares"]?.array ?? []).compactMap { FileStationService.file(from: $0, isShare: true) }
        return FileListPage(items: items, total: data["total"]?.int ?? items.count, offset: data["offset"]?.int ?? offset)
    }

    func list(folder: String, offset: Int, limit: Int, sort: FileSort, filter: FileTypeFilter = .all) async throws -> FileListPage {
        let version = try await caller.negotiate(API.list, supported: 1...2)
        var request = SynologyRequest(api: API.list, method: "list", version: version, context: .fileStation)
        request.add("folder_path", .string(folder))
        request.add("offset", .int(Int64(offset)))
        request.add("limit", .int(Int64(limit)))
        request.add("sort_by", .string(sort.field.serverValue))
        request.add("sort_direction", .string(sort.ascending ? "asc" : "desc"))
        request.add("filetype", .string(filter.rawValue))
        request.add("additional", .list(Self.additional))
        let data = try await caller.call(request)
        let items = (data["files"]?.array ?? []).compactMap { FileStationService.file(from: $0, isShare: false) }
        return FileListPage(items: items, total: data["total"]?.int ?? items.count, offset: data["offset"]?.int ?? offset)
    }

    /// Lists every entry below `folder` (recursively) for folder downloads.
    /// Bounded by `limit` entries to avoid runaway enumeration.
    func enumerate(folder: String, limit: Int = 50_000) async throws -> [RemoteFile] {
        var result: [RemoteFile] = []
        var pending = [folder]
        while let current = pending.popLast() {
            try Task.checkCancellation()
            var offset = 0
            while true {
                let page = try await list(folder: current, offset: offset, limit: 1000, sort: FileSort())
                for item in page.items {
                    result.append(item)
                    if item.isDirectory { pending.append(item.path) }
                }
                offset += page.items.count
                if page.items.isEmpty || offset >= page.total { break }
            }
            if result.count > limit { throw DSMError.partialCompletion(succeeded: 0, failed: result.count) }
        }
        return result
    }

    func info(paths: [String]) async throws -> [RemoteFile] {
        let version = try await caller.negotiate(API.list, supported: 1...2)
        var request = SynologyRequest(api: API.list, method: "getinfo", version: version, context: .fileStation)
        request.add("path", Self.paths(paths, version: version))
        request.add("additional", .list(Self.additional))
        let data = try await caller.call(request)
        return (data["files"]?.array ?? []).compactMap { entry in
            // getinfo reports missing paths with a `code` instead of failing the call.
            entry["code"] != nil ? nil : FileStationService.file(from: entry, isShare: false)
        }
    }

    /// Maps a tolerant wire entry into a `RemoteFile`. Entries without a path
    /// are dropped.
    static func file(from entry: JSONValue, isShare: Bool) -> RemoteFile? {
        guard let path = entry["path"]?.nonEmptyString else { return nil }
        let additional = entry["additional"]
        let time = additional?["time"]
        let owner = additional?["owner"]
        let isDirectory = entry.first("isdir", "is_dir")?.bool ?? isShare
        var file = RemoteFile(
            path: path,
            name: entry["name"]?.nonEmptyString ?? RemotePath.lastComponent(path),
            isDirectory: isDirectory,
            isShare: isShare,
            size: isDirectory ? nil : additional?["size"]?.int64,
            modified: time?["mtime"]?.date,
            created: time?["crtime"]?.date,
            owner: owner?["user"]?.nonEmptyString,
            group: owner?["group"]?.nonEmptyString,
            posixPermissions: additional?["perm"]?["posix"]?.int,
            typeCode: additional?["type"]?.nonEmptyString
        )
        file.freeBytes = additional?["volume_status"]?["freespace"]?.int64
        return file
    }

    // MARK: Changes

    func createFolder(in parent: String, name: String) async throws -> RemoteFile {
        let version = try await caller.negotiate(API.createFolder, supported: 1...2)
        var request = SynologyRequest(api: API.createFolder, method: "create", version: version, context: .fileStation)
        request.add("folder_path", Self.paths([parent], version: version))
        request.add("name", Self.paths([name], version: version))
        request.add("force_parent", .bool(false))
        let data = try await caller.call(request)
        if let folder = data["folders"]?.array?.first.flatMap({ FileStationService.file(from: $0, isShare: false) }) {
            return RemoteFile(path: folder.path, name: folder.name, isDirectory: true)
        }
        return RemoteFile(path: RemotePath.join(parent, name), isDirectory: true)
    }

    /// Creates nested folders for recursive uploads (`force_parent`).
    func ensureFolder(_ path: String) async throws {
        let version = try await caller.negotiate(API.createFolder, supported: 1...2)
        var request = SynologyRequest(api: API.createFolder, method: "create", version: version, context: .fileStation)
        request.add("folder_path", Self.paths([RemotePath.parent(of: path)], version: version))
        request.add("name", Self.paths([RemotePath.lastComponent(path)], version: version))
        request.add("force_parent", .bool(true))
        do {
            _ = try await caller.call(request)
        } catch DSMError.fileConflict {
            // Already exists — that's what we wanted.
        }
    }

    func rename(path: String, to newName: String) async throws -> RemoteFile {
        let version = try await caller.negotiate(API.rename, supported: 1...2)
        var request = SynologyRequest(api: API.rename, method: "rename", version: version, context: .fileStation)
        request.add("path", Self.paths([path], version: version))
        request.add("name", Self.paths([newName], version: version))
        request.add("additional", .list(Self.additional))
        let data = try await caller.call(request)
        if let file = data["files"]?.array?.first.flatMap({ FileStationService.file(from: $0, isShare: false) }) {
            return file
        }
        return RemoteFile(path: RemotePath.join(RemotePath.parent(of: path), newName), isDirectory: false)
    }

    /// Starts a copy or move. `overwrite == nil` asks DSM to report conflicts
    /// instead of silently replacing or skipping.
    func startCopyMove(paths: [String], destination: String, move: Bool, overwrite: Bool?) async throws -> String {
        let version = try await caller.negotiate(API.copyMove, supported: 1...3)
        var request = SynologyRequest(api: API.copyMove, method: "start", version: version, context: .fileStation)
        request.add("path", Self.paths(paths, version: version))
        request.add("dest_folder_path", .string(destination))
        if let overwrite { request.add("overwrite", .bool(overwrite)) }
        request.add("remove_src", .bool(move))
        request.add("accurate_progress", .bool(true))
        let data = try await caller.call(request)
        guard let taskID = data["taskid"]?.nonEmptyString else { throw DSMError.malformedResponse("Missing task id") }
        return taskID
    }

    func copyMoveStatus(taskID: String) async throws -> BackgroundTaskStatus {
        let version = try await caller.negotiate(API.copyMove, supported: 1...3)
        var request = SynologyRequest(api: API.copyMove, method: "status", version: version, context: .fileStation)
        request.add("taskid", .string(taskID))
        return Self.status(from: try await caller.call(request))
    }

    func stopCopyMove(taskID: String) async {
        guard let version = try? await caller.negotiate(API.copyMove, supported: 1...3) else { return }
        var request = SynologyRequest(api: API.copyMove, method: "stop", version: version, context: .fileStation)
        request.add("taskid", .string(taskID))
        _ = try? await caller.call(request)
    }

    func startDelete(paths: [String]) async throws -> String {
        let version = try await caller.negotiate(API.delete, supported: 1...2)
        var request = SynologyRequest(api: API.delete, method: "start", version: version, context: .fileStation)
        request.add("path", Self.paths(paths, version: version))
        request.add("accurate_progress", .bool(true))
        request.add("recursive", .bool(true))
        let data = try await caller.call(request)
        guard let taskID = data["taskid"]?.nonEmptyString else { throw DSMError.malformedResponse("Missing task id") }
        return taskID
    }

    func deleteStatus(taskID: String) async throws -> BackgroundTaskStatus {
        let version = try await caller.negotiate(API.delete, supported: 1...2)
        var request = SynologyRequest(api: API.delete, method: "status", version: version, context: .fileStation)
        request.add("taskid", .string(taskID))
        return Self.status(from: try await caller.call(request))
    }

    func stopDelete(taskID: String) async {
        guard let version = try? await caller.negotiate(API.delete, supported: 1...2) else { return }
        var request = SynologyRequest(api: API.delete, method: "stop", version: version, context: .fileStation)
        request.add("taskid", .string(taskID))
        _ = try? await caller.call(request)
    }

    static func status(from data: JSONValue) -> BackgroundTaskStatus {
        var progress = data["progress"]?.double
        if let value = progress, value > 1 { progress = value / 100 }
        return BackgroundTaskStatus(
            finished: data["finished"]?.bool ?? false,
            progress: progress.map { min(max($0, 0), 1) },
            processedBytes: data["processed_size"]?.int64,
            totalBytes: data["total"]?.int64,
            processedItems: data["processed_num"]?.int,
            totalItems: data["total"]?.int,
            failedPaths: data["errors"]?.array?.compactMap { $0["path"]?.nonEmptyString } ?? []
        )
    }

    // MARK: Search

    func startSearch(folders: [String], pattern: String) async throws -> String {
        let version = try await caller.negotiate(API.search, supported: 1...2)
        var request = SynologyRequest(api: API.search, method: "start", version: version, context: .fileStation)
        request.add("folder_path", Self.paths(folders, version: version))
        request.add("recursive", .bool(true))
        request.add("pattern", .string(pattern))
        let data = try await caller.call(request)
        guard let taskID = data["taskid"]?.nonEmptyString else { throw DSMError.malformedResponse("Missing search id") }
        return taskID
    }

    func searchResults(taskID: String, offset: Int, limit: Int) async throws -> (page: FileListPage, finished: Bool) {
        let version = try await caller.negotiate(API.search, supported: 1...2)
        var request = SynologyRequest(api: API.search, method: "list", version: version, context: .fileStation)
        request.add("taskid", .string(taskID))
        request.add("offset", .int(Int64(offset)))
        request.add("limit", .int(Int64(limit)))
        request.add("sort_by", .string("name"))
        request.add("sort_direction", .string("asc"))
        request.add("additional", .list(Self.additional))
        let data = try await caller.call(request)
        let items = (data["files"]?.array ?? []).compactMap { FileStationService.file(from: $0, isShare: false) }
        return (FileListPage(items: items, total: data["total"]?.int ?? items.count, offset: offset), data["finished"]?.bool ?? true)
    }

    /// Stops and cleans a search task; best effort.
    func endSearch(taskID: String) async {
        guard let version = try? await caller.negotiate(API.search, supported: 1...2) else { return }
        for method in ["stop", "clean"] {
            var request = SynologyRequest(api: API.search, method: method, version: version, context: .fileStation, timeout: 8)
            request.add("taskid", .string(taskID))
            _ = try? await caller.call(request)
        }
    }

    // MARK: Share links

    func shareLinkOptions() async -> ShareLinkOptions? {
        guard let descriptor = await caller.descriptor(for: API.sharing) else { return nil }
        // The documented Sharing API accepts password, expiry, and multiple
        // paths from version 1.
        return ShareLinkOptions(supportsPassword: descriptor.maxVersion >= 1, supportsExpiry: descriptor.maxVersion >= 1,
                                supportsMultipleItems: descriptor.maxVersion >= 1)
    }

    func createShareLinks(paths: [String], password: String?, expires: Date?) async throws -> [ShareLink] {
        let version = try await caller.negotiate(API.sharing, supported: 1...3)
        var request = SynologyRequest(api: API.sharing, method: "create", version: version, context: .fileStation)
        request.add("path", Self.paths(paths, version: version))
        if let password, !password.isEmpty { request.add("password", .string(password)) }
        if let expires {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            request.add("date_expired", .string(formatter.string(from: expires)))
        }
        let data = try await caller.call(request)
        let links = Self.shareLinks(from: data)
        guard !links.isEmpty else { throw DSMError.malformedResponse("No links returned") }
        return links
    }

    static func shareLinks(from data: JSONValue) -> [ShareLink] {
        (data["links"]?.array ?? []).compactMap { entry in
            if let code = entry["error"]?.int, code != 0 { return nil }
            guard let urlText = entry["url"]?.nonEmptyString, let url = URL(string: urlText) else { return nil }
            let path = entry["path"]?.nonEmptyString ?? ""
            return ShareLink(id: entry["id"]?.nonEmptyString ?? urlText, url: url, path: path,
                             name: entry["name"]?.nonEmptyString ?? RemotePath.lastComponent(path),
                             expires: entry["date_expired"]?.date, hasPassword: entry["has_password"]?.bool ?? false)
        }
    }

    // MARK: Transfers

    func downloadRequest(path: String) async throws -> SynologyRequest {
        let version = try await caller.negotiate(API.download, supported: 1...2)
        var request = SynologyRequest(api: API.download, method: "download", version: version, context: .fileStation, timeout: 60)
        request.add("path", Self.paths([path], version: version))
        request.add("mode", .string("download"))
        return request
    }

    func download(path: String, into fileURL: URL, progress: @escaping TransferProgressHandler) async throws -> DownloadResult {
        try await caller.download(try await downloadRequest(path: path), into: fileURL, progress: progress)
    }

    /// Streams a local file into `folder`. `conflict == nil` asks DSM to
    /// report an existing file instead of replacing or skipping it.
    func upload(fileURL: URL, remoteName: String, to folder: String, conflict: ConflictResolution?,
                modificationDate: Date?, progress: @escaping TransferProgressHandler) async throws {
        // Version 2 is the documented multipart contract (overwrite = true/false/omitted).
        let version = try await caller.negotiate(API.upload, supported: 2...2)
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard let length = (attributes?[.size] as? NSNumber)?.int64Value,
              FileManager.default.isReadableFile(atPath: fileURL.path) else {
            throw DSMError.localFileUnreadable(name: fileURL.lastPathComponent)
        }
        var request = SynologyRequest(api: API.upload, method: "upload", version: version, context: .fileStation, timeout: 120)
        request.add("path", .string(folder))
        request.add("create_parents", .bool(true))
        switch conflict {
        case .replace: request.add("overwrite", .string("true"))
        case .skip: request.add("overwrite", .string("false"))
        case .keepBoth, nil: break
        }
        if let modificationDate {
            request.add("mtime", .int(Int64(modificationDate.timeIntervalSince1970 * 1000)))
        }
        let part = MultipartBody.FilePart(fieldName: "file", filename: remoteName, contentType: "application/octet-stream",
                                          fileURL: fileURL, length: length)
        _ = try await caller.upload(request, file: part, progress: progress)
    }

    /// Fetches a thumbnail into memory (thumbnails are small).
    func thumbnail(path: String, size: String = "small") async throws -> Data {
        let version = try await caller.negotiate(API.thumb, supported: 1...2)
        var request = SynologyRequest(api: API.thumb, method: "get", version: version, context: .fileStation, timeout: 20)
        request.add("path", .string(path))
        request.add("size", .string(size))
        let temp = FileManager.default.temporaryDirectory.appending(path: "nasguy-thumb-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        _ = try await caller.download(request, into: temp, progress: { _, _ in })
        return try Data(contentsOf: temp)
    }
}
