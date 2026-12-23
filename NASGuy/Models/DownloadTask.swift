import Foundation

/// The kind of source a Download Station task was created from.
enum DownloadSourceType: Sendable, Hashable {
    case bittorrent
    case http
    case https
    case ftp
    case nzb
    case emule
    case other(String)

    init(wire: String?, uri: String?) {
        switch wire?.lowercased() {
        case "bt", "torrent", "magnet": self = .bittorrent
        case "http": self = uri?.lowercased().hasPrefix("https") == true ? .https : .http
        case "https": self = .https
        case "ftp", "sftp", "ftps": self = .ftp
        case "nzb": self = .nzb
        case "emule", "ed2k": self = .emule
        case .some(let other): self = .other(other)
        case .none:
            if let uri = uri?.lowercased() {
                if uri.hasPrefix("magnet:") { self = .bittorrent }
                else if uri.hasPrefix("https") { self = .https }
                else if uri.hasPrefix("http") { self = .http }
                else if uri.hasPrefix("ftp") { self = .ftp }
                else { self = .other("unknown") }
            } else {
                self = .other("unknown")
            }
        }
    }

    var title: String {
        switch self {
        case .bittorrent: "BitTorrent"
        case .http: "HTTP"
        case .https: "HTTPS"
        case .ftp: "FTP"
        case .nzb: "NZB"
        case .emule: "eMule"
        case .other(let raw): raw.uppercased()
        }
    }

    var isPeerToPeer: Bool {
        switch self {
        case .bittorrent, .emule: true
        default: false
        }
    }
}

struct DownloadTaskFile: Sendable, Hashable, Identifiable {
    var id: String { name }
    var name: String
    var size: Int64?
    var downloaded: Int64?
    var priority: String?
}

/// A Download Station task mapped from tolerant wire data. Missing values stay
/// `nil` and are omitted in the UI rather than shown as invented zeros.
struct DownloadTask: Identifiable, Sendable, Hashable {
    var id: String
    var title: String
    var sourceType: DownloadSourceType
    var status: DownloadTaskStatus
    /// Raw status value for redacted diagnostics when `status == .unknown`.
    var rawStatus: String
    var size: Int64?
    var downloaded: Int64?
    var uploaded: Int64?
    var downloadRate: Double?
    var uploadRate: Double?
    /// Share-relative destination such as `Downloads/ISOs`.
    var destination: String?
    var createdAt: Date?
    var startedAt: Date?
    var completedAt: Date?
    var connectedPeers: Int?
    var connectedSeeders: Int?
    var connectedLeechers: Int?
    var totalPeers: Int?
    var errorDetail: String?
    var files: [DownloadTaskFile]
    /// The link or file name the task was added from (a magnet link for magnet tasks).
    var uri: String? = nil
    /// Piece counts, when DSM reports them (a BitTorrent task's progress in pieces).
    var totalPieces: Int? = nil
    var downloadedPieces: Int? = nil
    /// How long the task has been seeding, in seconds.
    var seedingSeconds: Int? = nil

    var progress: Double? {
        if status == .finished || status == .seeding { return 1 }
        guard let size, size > 0, let downloaded else { return nil }
        return min(1, Double(downloaded) / Double(size))
    }

    /// Estimated time remaining; only calculable while downloading with a
    /// known size and a positive rate.
    var eta: TimeInterval? {
        guard status == .downloading, let size, size > 0, let downloaded, let downloadRate, downloadRate > 0 else { return nil }
        let remaining = max(0, size - downloaded)
        return Double(remaining) / downloadRate
    }

    var errorDescription: String? {
        guard status == .error else { return nil }
        return DownloadTask.describe(errorDetail: errorDetail)
    }

    static func describe(errorDetail: String?) -> String {
        switch errorDetail?.lowercased() {
        case "broken_link": "The link is broken or no longer available."
        case "destination_not_exist": "The destination folder doesn’t exist."
        case "destination_denied": "Download Station can’t write to the destination folder."
        case "disk_full": "The destination volume is full."
        case "quota_reached": "The storage quota has been reached."
        case "timeout": "The source stopped responding."
        case "exceed_max_file_system_size": "A file is too large for the destination file system."
        case "exceed_max_destination_size", "exceed_max_temp_size": "There isn’t enough space for this download."
        case "torrent_duplicate": "This torrent is already in Download Station."
        case "unsupported_url": "Download Station doesn’t support this link."
        case "invalid_torrent": "The torrent file isn’t valid."
        case "unknown", nil: "Download Station reported an error."
        case .some(let other): "Download Station reported an error (\(other.replacingOccurrences(of: "_", with: " ")))."
        }
    }
}

/// A validated line from the Add Download sheet.
struct DownloadSourceInput: Identifiable, Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case magnet
        case http
        case https
        case ftp
        case invalid(String)

        var title: String {
            switch self {
            case .magnet: "Magnet link"
            case .http: "HTTP"
            case .https: "HTTPS"
            case .ftp: "FTP"
            case .invalid(let reason): reason
            }
        }
    }

    var id: Int
    var text: String
    var kind: Kind

    var isValid: Bool {
        if case .invalid = kind { return false }
        return true
    }

    /// Parses newline-separated user input. Blank lines are ignored.
    static func parse(_ text: String) -> [DownloadSourceInput] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { index, line in DownloadSourceInput(id: index, text: line, kind: classify(line)) }
    }

    static func classify(_ line: String) -> Kind {
        let lower = line.lowercased()
        if lower.hasPrefix("magnet:?") {
            return lower.contains("xt=urn:") ? .magnet : .invalid("Magnet link is missing its hash")
        }
        guard let url = URL(string: line), let scheme = url.scheme?.lowercased() else {
            return .invalid("Not a link")
        }
        guard url.host() != nil, !(url.host() ?? "").isEmpty else { return .invalid("Link has no host") }
        switch scheme {
        case "http": return .http
        case "https": return .https
        case "ftp", "ftps", "sftp": return .ftp
        default: return .invalid("Unsupported link type")
        }
    }
}
