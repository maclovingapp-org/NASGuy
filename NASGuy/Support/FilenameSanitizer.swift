import Foundation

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
    /// atomic rename on the same volume.
    static func partialURL(for finalURL: URL) -> URL {
        finalURL.deletingLastPathComponent().appending(path: ".\(finalURL.lastPathComponent).nasguy-partial")
    }
}
