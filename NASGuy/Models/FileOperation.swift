import Foundation

/// A server-side File Station operation that runs as a background task on the
/// NAS (copy, move, delete) and is tracked by polling.
struct FileOperation: Identifiable, Sendable, Equatable {
    enum Kind: String, Sendable {
        case copy
        case move
        case delete
        case duplicate
        case compress
        case extract
        case open

        var verb: String {
            switch self {
            case .copy: "Copying"
            case .move: "Moving"
            case .delete: "Deleting"
            case .duplicate: "Duplicating"
            case .compress: "Compressing"
            case .extract: "Extracting"
            case .open: "Opening"
            }
        }

        var pastTense: String {
            switch self {
            case .copy: "Copied"
            case .move: "Moved"
            case .delete: "Deleted"
            case .duplicate: "Duplicated"
            case .compress: "Compressed"
            case .extract: "Extracted"
            case .open: "Opened"
            }
        }
    }

    enum State: Sendable, Equatable {
        case running
        case finished
        case cancelled
        case failed(ErrorPresentation)
        case partial(failedPaths: [String])

        var isTerminal: Bool { self != .running }
    }

    let id: UUID
    let kind: Kind
    let itemCount: Int
    let sourcePaths: [String]
    let destinationPath: String?
    var progress: Double?
    var processedBytes: Int64?
    var totalBytes: Int64?
    var state: State
    var startedAt: Date

    var summary: String {
        let noun = itemCount == 1 ? "1 item" : "\(itemCount) items"
        switch state {
        case .running: return "\(kind.verb) \(noun)…"
        case .finished: return "\(kind.pastTense) \(noun)"
        case .cancelled: return "Stopped \(kind.verb.lowercased()) \(noun)"
        case .failed(let presentation): return presentation.title
        case .partial(let failed): return "\(kind.pastTense) \(itemCount - failed.count) of \(itemCount); \(failed.count) failed"
        }
    }

    /// Directories whose contents change when the operation finishes.
    var affectedDirectories: Set<String> {
        // A copy leaves its sources untouched; move and delete change the source folders.
        var result: Set<String> = [.move, .delete].contains(kind) ? Set(sourcePaths.map(RemotePath.parent(of:))) : []
        if let destinationPath { result.insert(destinationPath) }
        return result
    }
}

/// How to handle a name that already exists at the destination.
enum ConflictResolution: String, Sendable, CaseIterable {
    case replace
    case keepBoth
    case skip

    var title: String {
        switch self {
        case .replace: "Replace"
        case .keepBoth: "Keep Both"
        case .skip: "Skip"
        }
    }
}

/// A private share link created through File Station. Never logged.
struct ShareLink: Identifiable, Sendable, Equatable {
    var id: String
    var url: URL
    var path: String
    var name: String
    var expires: Date?
    var hasPassword: Bool
}

/// Options offered by the negotiated Sharing API.
struct ShareLinkOptions: Sendable, Equatable {
    var supportsPassword: Bool
    var supportsExpiry: Bool
    var supportsMultipleItems: Bool
}

/// Where a search runs.
enum SearchScope: String, Sendable, CaseIterable, Identifiable {
    case currentFolder
    case allShares

    var id: String { rawValue }
    var title: String {
        switch self {
        case .currentFolder: "This Folder"
        case .allShares: "All Shared Folders"
        }
    }
}
