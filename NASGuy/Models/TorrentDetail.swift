import CryptoKit
import Foundation

/// How much Download Station should care about one file in a torrent.
enum TorrentFilePriority: String, Sendable, CaseIterable, Identifiable {
    case high
    case normal
    case low

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    init(wire: String?) {
        switch wire?.lowercased() {
        case "high": self = .high
        case "low": self = .low
        default: self = .normal
        }
    }
}

/// One file inside a torrent, as `SYNO.DownloadStation2.Task.BT.File` lists it.
struct TorrentFile: Sendable, Hashable, Identifiable {
    /// The file's index in the torrent; edits address files by it.
    var index: Int
    /// The path inside the torrent ("Season 1/Episode 1.mkv").
    var name: String
    var size: Int64?
    var downloaded: Int64?
    var priority: TorrentFilePriority
    /// Whether the file is downloaded at all ("skip" in the older API).
    var wanted: Bool

    var id: Int { index }

    var progress: Double? {
        guard let size, size > 0, let downloaded else { return nil }
        return min(1, Double(downloaded) / Double(size))
    }

    /// The last path component.
    var fileName: String { name.split(separator: "/").last.map(String.init) ?? name }
    /// The folders above the file, "" for files at the top.
    var folder: String {
        let parts = name.split(separator: "/")
        return parts.count > 1 ? parts.dropLast().joined(separator: "/") : ""
    }
}

/// A tracker of a torrent task. Field names differ between DSM releases, so
/// every value is optional.
struct TorrentTracker: Sendable, Hashable, Identifiable {
    var url: String
    /// DSM's status text ("Success", "Not connected", an error message).
    var status: String?
    /// Seconds until the next announce.
    var nextUpdate: Int?
    var seeds: Int?
    var peers: Int?

    var id: String { url }

    /// The host shown as the tracker's name.
    var host: String { URL(string: url)?.host() ?? url }
}

/// A peer connected to a torrent task.
struct TorrentPeer: Sendable, Hashable, Identifiable {
    var address: String
    var client: String?
    /// How much of the torrent the peer has, 0…1.
    var progress: Double?
    var downloadRate: Double?
    var uploadRate: Double?

    var id: String { address }
}

/// A torrent task's own settings, from `SYNO.DownloadStation2.Task.BT.get`.
/// Values are in Download Station's units, as its own task editor shows them:
/// rates in KB/s (0 = no limit), seeding ratio in percent, seeding time in minutes.
struct TorrentSettings: Sendable, Hashable {
    var maxDownloadRate: Int?
    var maxUploadRate: Int?
    var maxPeers: Int?
    var seedingRatio: Int?
    var seedingMinutes: Int?
    var destination: String?
}

/// What the torrent's own metadata says: the info hash and the magnet link.
struct TorrentIdentity: Sendable, Hashable {
    var infoHash: String
    var magnet: String
}

enum TorrentIdentityReader {
    /// Reads the info hash from a magnet link ("xt=urn:btih:…").
    static func identity(magnet: String) -> TorrentIdentity? {
        guard let components = URLComponents(string: magnet), components.scheme?.lowercased() == "magnet" else { return nil }
        let topic = components.queryItems?.first { $0.name == "xt" && ($0.value?.lowercased().hasPrefix("urn:btih:") ?? false) }?.value
        guard let hash = topic?.dropFirst("urn:btih:".count), !hash.isEmpty else { return nil }
        return TorrentIdentity(infoHash: String(hash).lowercased(), magnet: magnet)
    }

    /// Computes the info hash of a `.torrent` file (SHA-1 of its bencoded
    /// `info` dictionary) and builds a magnet link with its name and trackers.
    static func identity(torrent data: Data) -> TorrentIdentity? {
        guard let parsed = Bencode.infoDictionaryRange(in: data) else { return nil }
        let digest = Insecure.SHA1.hash(data: data[parsed.info])
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        var items = [URLQueryItem(name: "xt", value: "urn:btih:\(hash)")]
        if let name = parsed.name { items.append(URLQueryItem(name: "dn", value: name)) }
        items += parsed.trackers.map { URLQueryItem(name: "tr", value: $0) }
        var components = URLComponents()
        components.scheme = "magnet"
        components.queryItems = items
        // URLComponents leaves ":" and "/" in query values; magnet readers accept both forms.
        let magnet = components.string ?? "magnet:?xt=urn:btih:\(hash)"
        return TorrentIdentity(infoHash: hash, magnet: magnet)
    }
}

/// Just enough bencode to find a torrent's `info` dictionary, name and trackers.
enum Bencode {
    struct Parsed {
        var info: Range<Data.Index>
        var name: String?
        var trackers: [String]
    }

    static func infoDictionaryRange(in data: Data) -> Parsed? {
        var reader = Reader(data: data)
        guard let root = try? reader.value(), case .dictionary(let entries) = root.value else { return nil }
        guard let info = entries["info"], case .dictionary(let infoEntries) = info.value else { return nil }
        var trackers: [String] = []
        if case .string(let announce)? = entries["announce"]?.value { trackers.append(announce) }
        if case .list(let tiers)? = entries["announce-list"]?.value {
            for tier in tiers {
                guard case .list(let urls) = tier.value else { continue }
                for url in urls { if case .string(let text) = url.value, !trackers.contains(text) { trackers.append(text) } }
            }
        }
        var name: String?
        if case .string(let text)? = infoEntries["name"]?.value { name = text }
        return Parsed(info: info.range, name: name, trackers: trackers)
    }

    indirect enum Value {
        case integer(Int64)
        case string(String)
        case bytes
        case list([Node])
        case dictionary([String: Node])
    }

    struct Node {
        var value: Value
        var range: Range<Data.Index>
    }

    struct Malformed: Error {}

    struct Reader {
        let data: Data
        var position: Data.Index
        var depth = 0

        init(data: Data) {
            self.data = data
            position = data.startIndex
        }

        mutating func value() throws -> Node {
            guard position < data.endIndex, depth < 64 else { throw Malformed() }
            let start = position
            let byte = data[position]
            switch byte {
            case UInt8(ascii: "i"):
                position += 1
                let number = try readUntil(UInt8(ascii: "e"))
                return Node(value: .integer(Int64(number) ?? 0), range: start..<position)
            case UInt8(ascii: "l"):
                position += 1
                depth += 1
                var items: [Node] = []
                while position < data.endIndex, data[position] != UInt8(ascii: "e") { items.append(try value()) }
                try expect(UInt8(ascii: "e"))
                depth -= 1
                return Node(value: .list(items), range: start..<position)
            case UInt8(ascii: "d"):
                position += 1
                depth += 1
                var entries: [String: Node] = [:]
                while position < data.endIndex, data[position] != UInt8(ascii: "e") {
                    let key = try value()
                    guard case .string(let name) = key.value else { throw Malformed() }
                    entries[name] = try value()
                }
                try expect(UInt8(ascii: "e"))
                depth -= 1
                return Node(value: .dictionary(entries), range: start..<position)
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                guard let length = Int(try readUntil(UInt8(ascii: ":"))), length >= 0,
                      data.distance(from: position, to: data.endIndex) >= length else { throw Malformed() }
                let bytes = data[position..<(position + length)]
                position += length
                if let text = String(data: bytes, encoding: .utf8) { return Node(value: .string(text), range: start..<position) }
                return Node(value: .bytes, range: start..<position)
            default:
                throw Malformed()
            }
        }

        private mutating func readUntil(_ terminator: UInt8) throws -> String {
            guard let end = data[position...].firstIndex(of: terminator) else { throw Malformed() }
            let text = String(decoding: data[position..<end], as: UTF8.self)
            position = end + 1
            return text
        }

        private mutating func expect(_ byte: UInt8) throws {
            guard position < data.endIndex, data[position] == byte else { throw Malformed() }
            position += 1
        }
    }
}
