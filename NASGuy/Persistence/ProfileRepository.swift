import Foundation

/// Stores non-secret application state as JSON in the app's (sandboxed)
/// Application Support folder: saved NAS metadata, the last active profile,
/// recent destinations. Passwords and tokens are never written here.
struct ProfileRepository: Sendable {
    struct Snapshot: Codable, Sendable, Equatable {
        var profiles: [NASProfile] = []
        var lastActiveProfileID: UUID?
        var recentDownloadDestinations: [String] = []
        var lastVisitedFolders: [UUID: String] = [:]
    }

    let directory: URL
    private var fileURL: URL { directory.appending(path: "profiles.json") }

    init(directory: URL) {
        self.directory = directory
    }

    static func applicationSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return base.appending(path: "NAS Guy", directoryHint: .isDirectory)
    }

    func load() -> Snapshot {
        guard let data = try? Data(contentsOf: fileURL) else { return Snapshot() }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Snapshot.self, from: data)
        } catch {
            Log.persistence.error("Saved connections could not be read; starting fresh")
            // Keep the unreadable file for recovery rather than overwriting it silently,
            // beside one kept earlier.
            try? FileManager.default.moveItem(at: fileURL, to: FilenameSanitizer.uniqueURL(directory.appending(path: "profiles.unreadable.json")))
            return Snapshot()
        }
    }

    func save(_ snapshot: Snapshot) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(snapshot).write(to: fileURL, options: [.atomic])
        } catch {
            Log.persistence.error("Saving connections failed")
        }
    }
}

extension ProfileRepository.Snapshot {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try container.decodeIfPresent([NASProfile].self, forKey: .profiles) ?? []
        lastActiveProfileID = try container.decodeIfPresent(UUID.self, forKey: .lastActiveProfileID)
        recentDownloadDestinations = try container.decodeIfPresent([String].self, forKey: .recentDownloadDestinations) ?? []
        lastVisitedFolders = try container.decodeIfPresent([UUID: String].self, forKey: .lastVisitedFolders) ?? [:]
    }
}

/// Persists finished transfers (no secrets, no share links) for the history
/// list. Capped so it never grows without bound.
struct TransferHistoryRepository: Sendable {
    let directory: URL
    static let capacity = 300
    private var fileURL: URL { directory.appending(path: "transfer-history.json") }

    func load() -> [TransferRecord] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([TransferRecord].self, from: data)) ?? []
    }

    func save(_ records: [TransferRecord]) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(Array(records.suffix(Self.capacity))).write(to: fileURL, options: [.atomic])
        } catch {
            Log.persistence.error("Saving transfer history failed")
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
