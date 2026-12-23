import AppKit
import CryptoKit

/// Copies of NAS files kept in the app's cache to preview them or open them in an app.
enum LocalCopies {
    static func folder(_ kind: String, id: String) throws -> URL {
        let folder = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: kind, directoryHint: .isDirectory)
            .appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A locked copy of a file, fetched only if this version of it isn't here already.
    static func document(_ item: RemoteFile, fetch: @Sendable (URL) async throws -> Void) async throws -> URL {
        let version = "\(item.path)|\(item.size ?? -1)|\(item.modified?.timeIntervalSince1970 ?? 0)"
        let id = SHA256.hash(data: Data(version.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let folder = try folder("Opened", id: id)
        removeOld(in: folder.deletingLastPathComponent(), keeping: folder)
        let url = try FilenameSanitizer.destination(for: item.name, in: folder)
        // Without a date and size there's no telling whether it has changed.
        if item.modified != nil, item.size != nil, FileManager.default.fileExists(atPath: url.path) { return url }
        let partial = try Self.folder("Opened", id: "\(id)-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: partial) }
        let fetched = partial.appending(path: "file")
        try await fetch(fetched)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        try FileManager.default.moveItem(at: fetched, to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        return url
    }

    /// Copies opened more than a week ago.
    private static func removeOld(in parent: URL, keeping current: URL) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders where folder.lastPathComponent != current.lastPathComponent {
            let date = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now
            if date < .now.addingTimeInterval(-7 * 86_400) { try? FileManager.default.removeItem(at: folder) }
        }
    }

    @MainActor static func open(_ urls: [URL], with application: URL?) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        if let application {
            _ = try await NSWorkspace.shared.open(urls, withApplicationAt: application, configuration: configuration)
        } else {
            for url in urls { _ = try await NSWorkspace.shared.open(url, configuration: configuration) }
        }
    }
}
