import Foundation

/// Loads File Station thumbnails with bounded concurrency, de-duplicated
/// in-flight requests, and a small in-memory LRU cache. Rows request
/// thumbnails lazily and cancel when scrolled away, so table rendering never
/// waits on the network. A request nobody is waiting for any more is dropped:
/// flying through a folder of thousands of photos only fetches those on screen.
actor ThumbnailLoader {
    private let files: FileStationService
    private let semaphore = AsyncSemaphore(value: 4)
    private var cache: [String: Data] = [:]
    private var order: [String] = []
    private struct Request {
        var id: UUID
        var task: Task<Data?, any Error>
        var waiting: Int
    }

    private var inFlight: [String: Request] = [:]
    private var failures: Set<String> = []
    private let capacity = 250

    init(files: FileStationService) {
        self.files = files
    }

    func thumbnail(for path: String, size: String = "small") async -> Data? {
        let key = size + "|" + path
        if let cached = cache[key] {
            touch(key)
            return cached
        }
        if failures.contains(key) { return nil }
        if Task.isCancelled { return nil }
        let request: Request
        if let existing = inFlight[key] {
            inFlight[key]!.waiting += 1
            request = existing
        } else {
            let files = self.files
            let semaphore = self.semaphore
            let task = Task<Data?, any Error> {
                try await semaphore.withPermit {
                    try Task.checkCancellation()
                    return try await files.thumbnail(path: path, size: size)
                }
            }
            request = Request(id: UUID(), task: task, waiting: 1)
            inFlight[key] = request
        }
        let result = await withTaskCancellationHandler {
            await request.task.result
        } onCancel: {
            Task { await self.stopWaiting(for: key, id: request.id) }
        }
        // The first to come back stores it; the others find it done.
        guard inFlight[key]?.id == request.id else { return (try? result.get()) ?? nil }
        inFlight[key] = nil
        switch result {
        case .success(let data?) where !data.isEmpty:
            insert(data, for: key)
            return data
        case .success:
            failures.insert(key)
        case .failure(let error):
            // The NAS has no picture for it. A dropped connection says nothing about that, so it's asked again later.
            let mapped = error.asDSMError
            if !mapped.isCancellation, !mapped.isConnectivityFailure, !mapped.isAuthenticationFailure { failures.insert(key) }
        }
        return nil
    }

    private func stopWaiting(for key: String, id: UUID) {
        guard inFlight[key]?.id == id else { return }
        inFlight[key]!.waiting -= 1
        guard inFlight[key]!.waiting <= 0 else { return }
        inFlight[key]!.task.cancel()
        inFlight[key] = nil
    }

    func invalidate(path: String) {
        for key in cache.keys where key.hasSuffix("|" + path) { cache[key] = nil }
        order.removeAll { $0.hasSuffix("|" + path) }
        failures = failures.filter { !$0.hasSuffix("|" + path) }
    }

    private func insert(_ data: Data, for key: String) {
        cache[key] = data
        touch(key)
        while order.count > capacity {
            let evicted = order.removeFirst()
            cache[evicted] = nil
        }
    }

    private func touch(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}
