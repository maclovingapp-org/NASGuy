import Foundation

/// Download Station task state in NAS Guy's domain vocabulary.
///
/// DSM reports status as strings in the documented `SYNO.DownloadStation.Task`
/// API and as integers in newer package builds. Anything unrecognized maps to
/// `.unknown` while the raw value is retained for (redacted) diagnostics.
enum DownloadTaskStatus: Sendable, Hashable {
    case waiting
    case downloading
    case paused
    case finishing
    case finished
    case hashChecking
    case seeding
    case fileHostingWaiting
    case extracting
    case error
    case unknown

    init(wire: JSONValue?) {
        guard let wire else { self = .unknown; return }
        if case .string(let text) = wire, Int(text) == nil {
            self = DownloadTaskStatus(name: text)
        } else if let code = wire.int {
            self = DownloadTaskStatus(code: code)
        } else {
            self = .unknown
        }
    }

    init(name: String) {
        switch name.lowercased().trimmingCharacters(in: .whitespaces) {
        case "waiting": self = .waiting
        case "downloading": self = .downloading
        case "paused": self = .paused
        case "finishing": self = .finishing
        case "finished": self = .finished
        case "hash_checking", "hashchecking": self = .hashChecking
        case "seeding": self = .seeding
        case "filehosting_waiting": self = .fileHostingWaiting
        case "extracting": self = .extracting
        case "error": self = .error
        default: self = .unknown
        }
    }

    /// Numeric codes used by DownloadStation2 builds. Codes above 100 are errors.
    init(code: Int) {
        switch code {
        case 1: self = .waiting
        case 2: self = .downloading
        case 3: self = .paused
        case 4: self = .finishing
        case 5: self = .finished
        case 6: self = .hashChecking
        case 7: self = .seeding
        case 8: self = .fileHostingWaiting
        case 9: self = .extracting
        case 10: self = .error
        case 101...199: self = .error
        default: self = .unknown
        }
    }

    var title: String {
        switch self {
        case .waiting: "Waiting"
        case .downloading: "Downloading"
        case .paused: "Paused"
        case .finishing: "Finishing"
        case .finished: "Completed"
        case .hashChecking: "Checking"
        case .seeding: "Seeding"
        case .fileHostingWaiting: "Waiting for host"
        case .extracting: "Extracting"
        case .error: "Failed"
        case .unknown: "Unknown"
        }
    }

    var symbol: String {
        switch self {
        case .waiting, .fileHostingWaiting: "clock"
        case .downloading: "arrow.down.circle"
        case .paused: "pause.circle"
        case .finishing, .extracting: "gearshape.2"
        case .finished: "checkmark.circle"
        case .hashChecking: "checkmark.shield"
        case .seeding: "arrow.up.circle"
        case .error: "exclamationmark.triangle"
        case .unknown: "questionmark.circle"
        }
    }

    var isPausable: Bool {
        switch self {
        case .waiting, .downloading, .seeding, .hashChecking, .fileHostingWaiting: true
        default: false
        }
    }

    var isResumable: Bool {
        self == .paused || self == .error
    }

    /// Whether this task is moving data or about to (drives fast polling).
    var isActive: Bool {
        switch self {
        case .waiting, .downloading, .finishing, .hashChecking, .seeding, .fileHostingWaiting, .extracting: true
        default: false
        }
    }
}

/// Filters offered above the downloads table.
enum DownloadFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case active
    case paused
    case completed
    case failed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .active: "Active"
        case .paused: "Paused"
        case .completed: "Completed"
        case .failed: "Failed"
        }
    }

    var symbol: String {
        switch self {
        case .all: "tray.full"
        case .active: "arrow.down.circle"
        case .paused: "pause.circle"
        case .completed: "checkmark.circle"
        case .failed: "exclamationmark.triangle"
        }
    }

    func includes(_ status: DownloadTaskStatus) -> Bool {
        switch self {
        case .all: true
        case .active: status.isActive
        case .paused: status == .paused
        case .completed: status == .finished || status == .seeding
        case .failed: status == .error
        }
    }
}
