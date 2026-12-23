import Foundation
import os
import UniformTypeIdentifiers

/// A file or folder on the NAS as seen through File Station.
struct RemoteFile: Identifiable, Sendable, Hashable {
    var id: String { path }

    /// Absolute File Station path, e.g. `/Projects/Plans/Q3 “draft”.pdf`.
    var path: String
    var name: String
    var isDirectory: Bool
    var isShare: Bool
    var size: Int64?
    var modified: Date?
    var created: Date?
    var owner: String?
    var group: String?
    /// POSIX permission bits as DSM reports them (e.g. 755), when available.
    var posixPermissions: Int?
    /// DSM's short type code (e.g. "PDF"), when provided.
    var typeCode: String?
    /// Free space on the volume a shared folder is on.
    var freeBytes: Int64?

    init(path: String, name: String? = nil, isDirectory: Bool, isShare: Bool = false, size: Int64? = nil,
         modified: Date? = nil, created: Date? = nil, owner: String? = nil, group: String? = nil,
         posixPermissions: Int? = nil, typeCode: String? = nil) {
        self.path = path
        self.name = name ?? RemotePath.lastComponent(path)
        self.isDirectory = isDirectory
        self.isShare = isShare
        self.size = size
        self.modified = modified
        self.created = created
        self.owner = owner
        self.group = group
        self.posixPermissions = posixPermissions
        self.typeCode = typeCode
    }

    var fileExtension: String { (name as NSString).pathExtension.lowercased() }

    var contentType: UTType? {
        if isDirectory { return .folder }
        return FileTypeInfo.for(fileExtension).type
    }

    /// Localized kind, matching Finder's vocabulary where possible.
    var kind: String {
        if isShare { return "Shared Folder" }
        if isDirectory { return "Folder" }
        return FileTypeInfo.for(fileExtension).kind
    }

    var symbolName: String {
        if isShare { return "externaldrive.connected.to.line.below" }
        if isDirectory { return "folder" }
        return FileTypeInfo.for(fileExtension).symbolName
    }

    /// Files Quick Look can preview reasonably after a bounded download.
    var isPreviewable: Bool {
        guard !isDirectory, FileTypeInfo.for(fileExtension).isPreviewable else { return false }
        return (size ?? 0) <= RemoteFile.previewSizeLimit
    }

    /// Whether DSM can produce a thumbnail for this file.
    var hasThumbnail: Bool {
        !isDirectory && FileTypeInfo.for(fileExtension).hasThumbnail
    }

    static let previewSizeLimit: Int64 = 200 * 1024 * 1024

    var parentPath: String { RemotePath.parent(of: path) }

    /// Octal-style permission string ("rwxr-xr-x") when POSIX bits are known.
    var permissionString: String? {
        guard let posixPermissions else { return nil }
        let digits = String(posixPermissions).compactMap { Int(String($0)) }
        guard digits.count == 3 else { return String(posixPermissions) }
        return digits.map { digit in
            (digit & 4 != 0 ? "r" : "-") + (digit & 2 != 0 ? "w" : "-") + (digit & 1 != 0 ? "x" : "-")
        }.joined()
    }
}

/// Type-derived display facts, computed once per file extension. Table rows
/// ask for kind and icon on every redraw, and `UTType` lookups go through
/// Launch Services, so they're memoized for the life of the process.
struct FileTypeInfo: Sendable {
    let type: UTType?
    let kind: String
    let symbolName: String
    let isPreviewable: Bool
    let hasThumbnail: Bool

    private static let cache = OSAllocatedUnfairLock(initialState: [String: FileTypeInfo]())

    static func `for`(_ fileExtension: String) -> FileTypeInfo {
        if let cached = cache.withLock({ $0[fileExtension] }) { return cached }
        let info = FileTypeInfo(fileExtension: fileExtension)
        cache.withLock { $0[fileExtension] = info }
        return info
    }

    private init(fileExtension ext: String) {
        let type = ext.isEmpty ? nil : UTType(filenameExtension: ext)
        self.type = type
        if let description = type?.localizedDescription {
            kind = description.capitalizedFirstLetter
        } else {
            kind = ext.isEmpty ? "Document" : "\(ext.uppercased()) File"
        }
        symbolName = Self.symbol(for: type, ext: ext)
        let previewable: [UTType] = [.image, .pdf, .text, .movie, .audio, .rtf, .html, .json, .sourceCode, .presentation, .spreadsheet]
        isPreviewable = type.map { type in previewable.contains { type.conforms(to: $0) } } ?? false
        hasThumbnail = ((type?.conforms(to: .image) ?? false) && !["svg", "ico"].contains(ext))
            || (type?.conforms(to: .movie) ?? false)
    }

    private static func symbol(for type: UTType?, ext: String) -> String {
        guard let type else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return "film" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .archive) || ["zip", "rar", "7z", "gz", "tar", "bz2", "xz"].contains(ext) { return "doc.zipper" }
        if type.conforms(to: .sourceCode) || type.conforms(to: .script) { return "chevron.left.forwardslash.chevron.right" }
        if type.conforms(to: .spreadsheet) { return "tablecells" }
        if type.conforms(to: .presentation) { return "rectangle.on.rectangle" }
        if type.conforms(to: .text) { return "doc.text" }
        if type.conforms(to: .diskImage) { return "opticaldiscdrive" }
        return "doc"
    }
}

/// Path helpers for File Station's slash-separated absolute paths.
enum RemotePath {
    static let root = "/"

    static func lastComponent(_ path: String) -> String {
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        return trimmed.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? trimmed
    }

    static func parent(of path: String) -> String {
        var components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > 1 else { return root }
        components.removeLast()
        return "/" + components.joined(separator: "/")
    }

    static func join(_ base: String, _ name: String) -> String {
        base == root || base.isEmpty ? "/" + name : (base.hasSuffix("/") ? base + name : base + "/" + name)
    }

    /// Breadcrumb components from the share down: [("/", "Shares"), ("/Projects", "Projects"), …].
    static func breadcrumbs(_ path: String) -> [(path: String, name: String)] {
        var result: [(String, String)] = [(root, "Shared Folders")]
        var current = ""
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            current += "/" + component
            result.append((current, String(component)))
        }
        return result
    }

    static func shareName(of path: String) -> String? {
        path.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init)
    }

    /// Whether `path` is `ancestor` or inside it.
    static func isWithin(_ path: String, ancestor: String) -> Bool {
        if ancestor == root { return true }
        return path == ancestor || path.hasPrefix(ancestor.hasSuffix("/") ? ancestor : ancestor + "/")
    }
}

/// Server-side sort fields supported by File Station's list methods.
enum FileSortField: String, Sendable, CaseIterable, Codable {
    case name
    case size
    case kind
    case modified
    case created
    case owner

    /// File Station `sort_by` parameter value.
    var serverValue: String {
        switch self {
        case .name: "name"
        case .size: "size"
        case .kind: "type"
        case .modified: "mtime"
        case .created: "crtime"
        case .owner: "user"
        }
    }

    /// Shared-folder listing (`list_share`) supports a smaller set of fields.
    var shareServerValue: String {
        switch self {
        case .name, .kind, .size: "name"
        case .modified: "mtime"
        case .created: "crtime"
        case .owner: "user"
        }
    }
}

struct FileSort: Sendable, Hashable, Codable {
    var field: FileSortField = .name
    var ascending = true
}

private extension String {
    var capitalizedFirstLetter: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}
