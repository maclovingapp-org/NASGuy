import Foundation

/// Keeps app-scoped security-scoped bookmarks for folders the user chose as
/// download destinations, so the sandboxed app can reuse them across launches
/// without asking again. Bookmarks are not secrets and live next to the
/// profile metadata.
final class SecurityScopedBookmarkStore: @unchecked Sendable {
    // Invariant: `bookmarks` is only accessed while holding `lock`.
    private let lock = NSLock()
    private var bookmarks: [String: Data]
    private let fileURL: URL?

    init(directory: URL?) {
        fileURL = directory?.appending(path: "bookmarks.plist")
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let decoded = try? PropertyListDecoder().decode([String: Data].self, from: data) {
            bookmarks = decoded
        } else {
            bookmarks = [:]
        }
    }

    /// Records a bookmark for a user-selected folder.
    func remember(_ url: URL) {
        guard let data = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            Log.persistence.error("Couldn’t create a bookmark for a chosen folder")
            return
        }
        lock.withLock { bookmarks[url.standardizedFileURL.path] = data }
        persist()
    }

    /// Resolves a stored bookmark and starts accessing it. The caller must call
    /// `stopAccessingSecurityScopedResource()` when done.
    func resolveAndAccess(path: String) -> URL? {
        guard let data = lock.withLock({ bookmarks[path] }) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            forget(path: path)
            return nil
        }
        guard url.startAccessingSecurityScopedResource() else { return nil }
        if stale { remember(url) }
        return url
    }

    var knownPaths: [String] { lock.withLock { Array(bookmarks.keys).sorted() } }

    func forget(path: String) {
        _ = lock.withLock { bookmarks.removeValue(forKey: path) }
        persist()
    }

    private func persist() {
        guard let fileURL else { return }
        let snapshot = lock.withLock { bookmarks }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListEncoder().encode(snapshot).write(to: fileURL, options: .atomic)
        } catch {
            Log.persistence.error("Saving bookmarks failed")
        }
    }
}
