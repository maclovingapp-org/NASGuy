import Foundation
import Observation

/// Where the Files section opens after connecting.
enum FilesStartLocation: String, CaseIterable, Identifiable, Sendable {
    case sharedFolders
    case lastFolder

    var id: String { rawValue }
    var title: String {
        switch self {
        case .sharedFolders: "Shared Folders"
        case .lastFolder: "Last Visited Folder"
        }
    }
}

/// User preferences (non-secret) backed by `UserDefaults`.
@MainActor
@Observable
final class SettingsStore {
    @ObservationIgnored private let defaults: UserDefaults

    var reopenLastConnection: Bool { didSet { defaults.set(reopenLastConnection, forKey: Keys.reopen) } }
    var filesStartLocation: FilesStartLocation { didSet { defaults.set(filesStartLocation.rawValue, forKey: Keys.filesStart) } }
    var appearance: AppearanceMode { didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) } }
    var foldersFirst: Bool { didSet { defaults.set(foldersFirst, forKey: Keys.foldersFirst) } }
    var confirmDeleteCompletedDownloads: Bool { didSet { defaults.set(confirmDeleteCompletedDownloads, forKey: Keys.confirmDelete) } }
    var transferConcurrency: Int {
        didSet {
            let clamped = min(max(transferConcurrency, TransferCoordinator.limitRange.lowerBound), TransferCoordinator.limitRange.upperBound)
            if clamped != transferConcurrency { transferConcurrency = clamped; return }
            defaults.set(transferConcurrency, forKey: Keys.concurrency)
        }
    }
    var byteStyle: ByteUnitStyle {
        didSet {
            defaults.set(byteStyle.rawValue, forKey: Keys.byteStyle)
            Format.byteStyle = byteStyle
        }
    }
    var preserveModificationDates: Bool { didSet { defaults.set(preserveModificationDates, forKey: Keys.preserveDates) } }
    /// Path of a download folder chosen in Settings (resolved through a
    /// security-scoped bookmark). `nil` means ask every time.
    var defaultDownloadFolderPath: String? { didSet { defaults.set(defaultDownloadFolderPath, forKey: Keys.downloadFolder) } }
    /// Session-only; never persisted.
    var diagnosticLevel: DiagnosticLevel = .standard {
        didSet { Task { await DiagnosticJournal.shared.setLevel(diagnosticLevel) } }
    }

    private enum Keys {
        static let reopen = "reopenLastConnection"
        static let filesStart = "filesStartLocation"
        static let appearance = "appearanceMode"
        static let foldersFirst = "foldersFirst"
        static let confirmDelete = "confirmDeleteCompletedDownloads"
        static let concurrency = "transferConcurrency"
        static let byteStyle = "byteUnitStyle"
        static let preserveDates = "preserveModificationDates"
        static let downloadFolder = "defaultDownloadFolderPath"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reopenLastConnection = defaults.object(forKey: Keys.reopen) as? Bool ?? true
        filesStartLocation = FilesStartLocation(rawValue: defaults.string(forKey: Keys.filesStart) ?? "") ?? .sharedFolders
        appearance = AppearanceMode(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        foldersFirst = defaults.object(forKey: Keys.foldersFirst) as? Bool ?? true
        confirmDeleteCompletedDownloads = defaults.object(forKey: Keys.confirmDelete) as? Bool ?? true
        let storedConcurrency = defaults.integer(forKey: Keys.concurrency)
        transferConcurrency = storedConcurrency == 0 ? 3 : min(max(storedConcurrency, 1), 6)
        byteStyle = ByteUnitStyle(rawValue: defaults.string(forKey: Keys.byteStyle) ?? "") ?? .decimal
        preserveModificationDates = defaults.object(forKey: Keys.preserveDates) as? Bool ?? true
        defaultDownloadFolderPath = defaults.string(forKey: Keys.downloadFolder)
        Format.byteStyle = byteStyle
    }

    /// Non-sensitive settings lines for diagnostics.
    var diagnosticLines: [String] {
        [
            "reopenLastConnection=\(reopenLastConnection)",
            "filesStartLocation=\(filesStartLocation.rawValue)",
            "appearance=\(appearance.rawValue)",
            "foldersFirst=\(foldersFirst)",
            "confirmDeleteCompletedDownloads=\(confirmDeleteCompletedDownloads)",
            "transferConcurrency=\(transferConcurrency)",
            "byteStyle=\(byteStyle.rawValue)",
            "preserveModificationDates=\(preserveModificationDates)",
            "defaultDownloadFolderSet=\(defaultDownloadFolderPath != nil)",
            "diagnosticLevel=\(diagnosticLevel.rawValue)",
        ]
    }
}
