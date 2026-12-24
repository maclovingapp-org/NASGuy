import Foundation
import os

/// Makes server-provided names safe to create on this Mac and guarantees a
/// remote path can never escape the destination folder the user picked.
enum FilenameSanitizer {
    /// Returns a single safe path component: no separators, no control
    /// characters, never `.` or `..`, trimmed, and at most 255 UTF-8 bytes.
    static func sanitize(_ name: String) -> String {
        var cleaned = String(name.unicodeScalars.map { scalar -> Character in
            switch scalar {
            case "/", ":", "\\", "\u{0}": return "_"
            case _ where scalar.properties.generalCategory == .control: return "_"
            case _ where scalar.properties.generalCategory == .format && scalar.value >= 0x202A && scalar.value <= 0x202E:
                // Bidirectional overrides can disguise extensions (e.g. "txt.exe").
                return "_"
            default: return Character(scalar)
            }
        })
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned == "." || cleaned == ".." || cleaned.isEmpty { cleaned = "Untitled" }
        if cleaned.hasPrefix("..") { cleaned = "_" + cleaned.dropFirst(2) }
        return truncate(cleaned, maxBytes: 255)
    }

    /// Truncates to a UTF-8 byte budget without splitting a character, keeping the extension.
    static func truncate(_ name: String, maxBytes: Int) -> String {
        guard name.utf8.count > maxBytes else { return name }
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty || ext.utf8.count > 32 ? "" : "." + ext
        var base = suffix.isEmpty ? name : String(name.dropLast(suffix.count))
        while base.utf8.count + suffix.utf8.count > maxBytes, !base.isEmpty { base.removeLast() }
        return base + suffix
    }

    /// Resolves `name` inside `folder`, refusing anything that would land
    /// outside it (after symlink and `..` resolution).
    static func destination(for name: String, in folder: URL) throws -> URL {
        let safeName = sanitize(name)
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = root.appending(path: safeName, directoryHint: .notDirectory).standardizedFileURL
        guard isContained(candidate, in: root) else { throw DSMError.unsafeRemotePath }
        return candidate
    }

    /// Maps a remote path below `remoteRoot` to sanitized local components.
    /// Rejects anything not strictly inside the remote root.
    static func relativeComponents(remotePath: String, remoteRoot: String) throws -> [String] {
        guard RemotePath.isWithin(remotePath, ancestor: remoteRoot), remotePath != remoteRoot else {
            throw DSMError.unsafeRemotePath
        }
        let rootCount = remoteRoot == RemotePath.root ? 0 : remoteRoot.split(separator: "/").count
        let components = remotePath.split(separator: "/", omittingEmptySubsequences: true).dropFirst(rootCount).map(String.init)
        guard !components.isEmpty, !components.contains(where: { $0 == ".." || $0 == "." }) else {
            throw DSMError.unsafeRemotePath
        }
        return components.map(sanitize)
    }

    /// Builds a nested local URL from sanitized components and verifies containment.
    static func destination(components: [String], in folder: URL, isDirectory: Bool) throws -> URL {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        var url = root
        for (index, component) in components.enumerated() {
            let last = index == components.count - 1
            url = url.appending(path: sanitize(component), directoryHint: last && !isDirectory ? .notDirectory : .isDirectory)
        }
        url = url.standardizedFileURL
        guard isContained(url, in: root) else { throw DSMError.unsafeRemotePath }
        return url
    }

    static func isContained(_ url: URL, in root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
    }

    /// "Report.pdf" → "Report 2.pdf", "Report 3.pdf", … until unused.
    static func uniqueName(_ name: String, existing: Set<String>) -> String {
        guard existing.contains(name) else { return name }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var index = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            if !existing.contains(candidate) { return candidate }
            index += 1
        }
    }

    /// A local URL that doesn't exist yet, using the same numbering.
    static func uniqueURL(_ url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        var existing = Set<String>()
        let name = url.lastPathComponent
        var candidate = name
        while FileManager.default.fileExists(atPath: folder.appending(path: candidate).path) {
            existing.insert(candidate)
            candidate = uniqueName(name, existing: existing)
        }
        return folder.appending(path: candidate)
    }

    /// Hidden partial-file name in the same folder, so the final move is an
    /// atomic rename on the same volume. Shortened so that a name of the
    /// longest length a disk takes still leaves room for the ending.
    static func partialURL(for finalURL: URL, attempt: Int = 1) -> URL {
        let name = truncate(finalURL.lastPathComponent, maxBytes: 200)
        return finalURL.deletingLastPathComponent().appending(path: ".\(name)\(attempt == 1 ? "" : " \(attempt)").nasguy-partial")
    }
}

/// Partial files being written now. Two downloads into the same place (a file fetched twice, or two names
/// that only differ in capitals) must not write into the same partial file. The name is otherwise always
/// the same for a file, so what a crash leaves behind is replaced by the next try.
enum PartialFiles {
    private static let inUse = OSAllocatedUnfairLock(initialState: Set<String>())

    static func claim(for finalURL: URL) -> URL {
        inUse.withLock { inUse in
            var attempt = 1
            while true {
                let url = FilenameSanitizer.partialURL(for: finalURL, attempt: attempt)
                if inUse.insert(key(url)).inserted { return url }
                attempt += 1
            }
        }
    }

    static func release(_ url: URL) {
        inUse.withLock { _ = $0.remove(key(url)) }
    }

    private static func key(_ url: URL) -> String { url.path.precomposedStringWithCanonicalMapping.lowercased() }
}

/// Where each item of a NAS folder goes on this Mac.
///
/// A NAS keeps "Notes.txt" and "notes.txt" apart, and allows names a Mac doesn't. Items whose local names
/// would be the same get numbers, so none silently replaces another.
struct FolderLayout {
    struct Item: Equatable {
        var remote: RemoteFile
        var local: URL
    }

    private(set) var items: [Item] = []
    /// Entries left out because their path isn't inside the folder.
    private(set) var skipped = 0

    init(entries: [RemoteFile], remoteRoot: String, root: URL) {
        var folders: [String: URL] = [remoteRoot: root]
        var names: [URL: LocalNames] = [:]
        func place(_ path: String, isDirectory: Bool) -> URL? {
            if isDirectory, let known = folders[path] { return known }
            let parentPath = RemotePath.parent(of: path)
            guard parentPath.count < path.count, let parent = folders[parentPath] ?? place(parentPath, isDirectory: true) else { return nil }
            let name = FilenameSanitizer.sanitize(RemotePath.lastComponent(path))
            let unique = names[parent, default: LocalNames()].next(name)
            let url = parent.appending(path: unique, directoryHint: isDirectory ? .isDirectory : .notDirectory)
            if isDirectory { folders[path] = url }
            return url
        }
        for entry in entries {
            guard (try? FilenameSanitizer.relativeComponents(remotePath: entry.path, remoteRoot: remoteRoot)) != nil,
                  let local = place(entry.path, isDirectory: entry.isDirectory) else { skipped += 1; continue }
            items.append(Item(remote: entry, local: local))
        }
    }
}

/// Hands out names for one folder on this Mac, numbering those that would be the same file there.
struct LocalNames {
    private var taken: Set<String> = []

    /// `name`, or `name` with a number when it's already been handed out.
    mutating func next(_ name: String) -> String {
        var candidate = name
        var number = 2
        let ext = (name as NSString).pathExtension
        while !taken.insert(candidate.precomposedStringWithCanonicalMapping.lowercased()).inserted {
            let ending = " \(number)" + (ext.isEmpty ? "" : ".\(ext)")
            let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
            candidate = FilenameSanitizer.truncate(base, maxBytes: max(1, 255 - ending.utf8.count)) + ending
            number += 1
        }
        return candidate
    }
}
