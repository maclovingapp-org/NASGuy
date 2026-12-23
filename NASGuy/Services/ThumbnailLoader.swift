import Foundation

/// Loads File Station thumbnails with bounded concurrency, de-duplicated
/// in-flight requests, and a small in-memory LRU cache. Rows request
/// thumbnails lazily and cancel when scrolled away, so table rendering never
/// waits on the network.
actor ThumbnailLoader {
    private let files: FileStationService
    private let semaphore = AsyncSemaphore(value: 4)
    private var cache: [String: Data] = [:]
    private var order: [String] = []
    private var inFlight: [String: Task<Data?, Never>] = [:]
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
        if let existing = inFlight[key] { return await existing.value }
        let files = self.files
        let semaphore = self.semaphore
        let task = Task<Data?, Never> {
            do {
                return try await semaphore.withPermit {
                    try Task.checkCancellation()
                    return try await files.thumbnail(path: path, size: size)
                }
            } catch {
                return nil
            }
        }
        inFlight[key] = task
        let data = await task.value
        inFlight[key] = nil
        if let data, !data.isEmpty {
            insert(data, for: key)
        } else if !Task.isCancelled {
            failures.insert(key)
        }
        return data
    }

    func invalidate(path: String) {
        for key in cache.keys where key.hasSuffix("|" + path) { cache[key] = nil }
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
