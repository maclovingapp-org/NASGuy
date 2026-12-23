import Foundation

/// A folder's size, as added up by the NAS.
struct FolderSize: Sendable, Equatable {
    var bytes: Int64
    var files: Int
    var folders: Int
}

/// Compressing, extracting and folder sizes. Each is a background task on the
/// NAS: start it, then ask for its status until it's finished.
extension FileStationService {
    /// Zips `paths` into `archive` (a full path ending in .zip).
    func startCompress(paths: [String], archive: String) async throws -> String {
        let version = try await caller.negotiate(API.compress, supported: 1...3)
        var request = SynologyRequest(api: API.compress, method: "start", version: version, context: .fileStation)
        request.add("path", Self.paths(paths, version: version))
        request.add("dest_file_path", .string(archive))
        request.add("level", .string("moderate"))
        request.add("mode", .string("add"))
        request.add("format", .string("zip"))
        return try await startTask(request)
    }

    /// Unpacks an archive into `destination`, in a folder named after it.
    func startExtract(archive: String, destination: String) async throws -> String {
        let version = try await caller.negotiate(API.extract, supported: 1...2)
        var request = SynologyRequest(api: API.extract, method: "start", version: version, context: .fileStation)
        request.add("file_path", .string(archive))
        request.add("dest_folder_path", .string(destination))
        request.add("overwrite", .bool(false))
        request.add("keep_dir", .bool(true))
        request.add("create_subfolder", .bool(true))
        return try await startTask(request)
    }

    func taskStatus(_ api: String, taskID: String) async throws -> BackgroundTaskStatus {
        Self.status(from: try await caller.call(try await taskRequest(api, "status", taskID: taskID)))
    }

    func stopTask(_ api: String, taskID: String) async {
        guard let request = try? await taskRequest(api, "stop", taskID: taskID) else { return }
        _ = try? await caller.call(request)
    }

    /// Adds up everything in a folder. Cancelling stops the count on the NAS.
    func folderSize(_ path: String) async throws -> FolderSize {
        let version = try await caller.negotiate(API.dirSize, supported: 1...2)
        var request = SynologyRequest(api: API.dirSize, method: "start", version: version, context: .fileStation)
        request.add("path", Self.paths([path], version: version))
        let taskID = try await startTask(request)
        do {
            var attempt = 0
            while true {
                let data = try await caller.call(try await taskRequest(API.dirSize, "status", taskID: taskID))
                if data["finished"]?.bool ?? false {
                    return FolderSize(bytes: data["total_size"]?.int64 ?? 0, files: data["num_file"]?.int ?? 0, folders: data["num_dir"]?.int ?? 0)
                }
                try await Task.sleep(for: RetryPolicy.taskPolling.delay(forAttempt: attempt))
                attempt += 1
            }
        } catch {
            let service = self
            Task { await service.stopTask(API.dirSize, taskID: taskID) }
            throw error
        }
    }

    /// Everything directly in a folder, a page at a time.
    func allItems(in folder: String, sort: FileSort, foldersFirst: Bool, limit: Int = 10_000) async throws -> [RemoteFile] {
        var result: [RemoteFile] = []
        for filter in foldersFirst ? [FileTypeFilter.directories, .files] : [.all] {
            var offset = 0
            while result.count < limit {
                try Task.checkCancellation()
                let page = try await list(folder: folder, offset: offset, limit: 1000, sort: sort, filter: filter)
                result += page.items
                offset += page.items.count
                if page.items.isEmpty || offset >= page.total { break }
            }
        }
        return result
    }

    private func startTask(_ request: SynologyRequest) async throws -> String {
        let data = try await caller.call(request)
        guard let taskID = data["taskid"]?.nonEmptyString else { throw DSMError.malformedResponse("Missing task id") }
        return taskID
    }

    private func taskRequest(_ api: String, _ method: String, taskID: String) async throws -> SynologyRequest {
        let version = try await caller.negotiate(api, supported: 1...3)
        var request = SynologyRequest(api: api, method: method, version: version, context: .fileStation)
        request.add("taskid", .string(taskID))
        return request
    }
}
