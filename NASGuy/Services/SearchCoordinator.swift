import Foundation

/// One server-side File Station search, from `start` to `clean`.
///
/// DSM runs searches as background tasks: `start` returns a task ID, `list`
/// is polled until `finished`, and `stop`/`clean` release server resources.
/// The session pages results on demand and always cleans up when closed.
actor SearchSession {
    nonisolated let generation: Int
    nonisolated let query: String
    private let files: FileStationService
    private var taskID: String?
    private(set) var results: [RemoteFile] = []
    private(set) var total = 0
    private(set) var finished = false
    private var closed = false
    static let pageSize = 200

    init(generation: Int, query: String, files: FileStationService) {
        self.generation = generation
        self.query = query
        self.files = files
    }

    struct Update: Sendable, Equatable {
        var generation: Int
        var results: [RemoteFile]
        var total: Int
        var finished: Bool
    }

    /// Starts the server task and polls (with bounded backoff) until DSM
    /// reports it finished, delivering the first page as it fills.
    func run(folders: [String], onUpdate: @escaping @Sendable (Update) async -> Void) async throws {
        let id = try await files.startSearch(folders: folders, pattern: query)
        guard !closed else { await files.endSearch(taskID: id); throw CancellationError() }
        taskID = id
        var attempt = 0
        while !Task.isCancelled, !closed {
            let (page, done) = try await files.searchResults(taskID: id, offset: 0, limit: max(Self.pageSize, results.count))
            try Task.checkCancellation()
            results = page.items
            total = page.total
            finished = done
            await onUpdate(Update(generation: generation, results: results, total: total, finished: done))
            if done { return }
            try await Task.sleep(for: RetryPolicy.taskPolling.delay(forAttempt: attempt))
            attempt += 1
            if attempt > 400 { return } // ~20 minutes; stop polling a runaway search
        }
        throw CancellationError()
    }

    /// Fetches the next page of an existing search.
    func loadMore() async throws -> Update {
        guard let taskID, !closed else { throw CancellationError() }
        let (page, done) = try await files.searchResults(taskID: taskID, offset: results.count, limit: Self.pageSize)
        let known = Set(results.map(\.path))
        results.append(contentsOf: page.items.filter { !known.contains($0.path) })
        total = page.total
        finished = done
        return Update(generation: generation, results: results, total: total, finished: done)
    }

    var hasMore: Bool { results.count < total }

    /// Stops and cleans the server task. Safe to call more than once.
    func close() async {
        guard !closed else { return }
        closed = true
        if let taskID {
            self.taskID = nil
            await files.endSearch(taskID: taskID)
        }
    }
}

/// Hands out search sessions with increasing generation numbers so a stale
/// search can never replace newer results, and debounces keystrokes.
@MainActor
final class SearchCoordinator {
    private(set) var generation = 0
    private var current: SearchSession?
    private var task: Task<Void, Never>?
    let debounce: Duration

    init(debounce: Duration = .milliseconds(350)) {
        self.debounce = debounce
    }

    /// Cancels any running search and starts a new one after the debounce
    /// interval. `apply` is only invoked for the newest generation.
    func search(query: String, folders: [String], files: FileStationService,
                apply: @escaping @MainActor (SearchSession.Update) -> Void,
                failed: @escaping @MainActor (DSMError) -> Void) {
        cancel()
        generation += 1
        let generation = self.generation
        let session = SearchSession(generation: generation, query: query, files: files)
        current = session
        let debounce = self.debounce
        task = Task { [weak self] in
            do {
                try await Task.sleep(for: debounce)
                try await session.run(folders: folders) { update in
                    await MainActor.run {
                        guard let self, self.generation == update.generation else { return }
                        apply(update)
                    }
                }
            } catch {
                let mapped = error.asDSMError
                await session.close()
                guard !mapped.isCancellation, let self, self.generation == generation else { return }
                failed(mapped)
            }
        }
    }

    func loadMore(apply: @escaping @MainActor (SearchSession.Update) -> Void) async throws {
        guard let session = current else { return }
        let update = try await session.loadMore()
        guard update.generation == generation else { return }
        apply(update)
    }

    func hasMore() async -> Bool {
        await current?.hasMore ?? false
    }

    /// Cancels the running search and cleans the server task.
    func cancel() {
        task?.cancel()
        task = nil
        if let session = current {
            current = nil
            Task { await session.close() }
        }
        generation += 1
    }
}
