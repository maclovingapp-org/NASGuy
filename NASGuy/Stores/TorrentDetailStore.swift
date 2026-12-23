import AppKit
import Foundation
import Observation

/// The state of one torrent window: the task's live summary from
/// `DownloadStore`, plus its files, trackers, peers, settings and identity from
/// the torrent detail APIs, refreshed every two seconds while the window is open.
@MainActor
@Observable
final class TorrentDetailStore {
    enum Tab: String, CaseIterable, Identifiable {
        case general, files, trackers, peers, options
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    /// How a section's data stands.
    enum SectionState: Equatable {
        case loading
        case ready
        /// Download Station only lists this while the task downloads or seeds.
        case inactive
        /// This NAS's Download Station doesn't offer it.
        case unavailable
        case failed(String)
    }

    let taskID: String
    @ObservationIgnored private weak var app: AppStore?

    var tab: Tab = .general { didSet { if tab != oldValue { refreshNow() } } }

    private(set) var files: [TorrentFile] = []
    private(set) var filesState = SectionState.loading
    var fileQuery = ""
    var fileSelection: Set<Int> = []
    var collapsedFolders: Set<String> = []

    private(set) var trackers: [TorrentTracker] = []
    private(set) var trackersState = SectionState.loading
    var trackerSelection: Set<String> = []
    var isAddingTrackers = false

    private(set) var peers: [TorrentPeer] = []
    private(set) var peersState = SectionState.loading

    private(set) var settings: TorrentSettings?
    var draft = TorrentSettings()
    private(set) var settingsState = SectionState.loading
    private(set) var isSaving = false

    private(set) var identity: TorrentIdentity?
    private(set) var identityState = SectionState.loading

    /// Set briefly after a value is copied, for the button's checkmark.
    private(set) var copied: String?

    @ObservationIgnored private var pollTask: Task<Void, Never>?

    init(taskID: String, app: AppStore?) {
        self.taskID = taskID
        self.app = app
        if let tab = app?.environment.overrides.torrentTab.flatMap(Tab.init(rawValue:)) { self.tab = tab }
    }

    var downloads: DownloadStore? { app?.downloads }
    /// The task as the Downloads list last saw it (live speeds and progress).
    var task: DownloadTask? { downloads?.tasks.first { $0.id == taskID } }
    private var service: TorrentService? { downloads?.torrentService }

    // MARK: Lifecycle

    func start() {
        stop()
        pollTask = Task { [weak self] in
            // Every tab's count first, so the tabs don't change width as they're visited.
            await self?.loadFiles()
            await self?.loadTrackers()
            await self?.loadPeers()
            await self?.loadIdentity()
            await self?.loadSettings()
            while !Task.isCancelled {
                await self?.refreshCurrent()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refreshNow() {
        Task { await refreshCurrent() }
    }

    /// Refreshes what the open tab shows. General needs files for its folder
    /// count; the others load their own list.
    private func refreshCurrent() async {
        switch tab {
        case .general, .files: await loadFiles()
        case .trackers: await loadTrackers()
        case .peers: await loadPeers()
        case .options: break
        }
    }

    private func state(for error: Error) -> SectionState {
        if TorrentService.isInactive(error) { return .inactive }
        switch error.asDSMError {
        case .apiUnavailable, .unsupportedAPIVersion: return .unavailable
        case let other: return .failed(other.presentation.message)
        }
    }

    // MARK: Loading

    func loadFiles() async {
        guard let service else { return }
        do {
            let fresh = try await service.files(taskID: taskID)
            if fresh != files { files = fresh }
            filesState = .ready
            fileSelection.formIntersection(Set(fresh.map(\.index)))
        } catch is CancellationError {
        } catch {
            filesState = state(for: error)
        }
    }

    func loadTrackers() async {
        guard let service else { return }
        do {
            let fresh = try await service.trackers(taskID: taskID)
            if fresh != trackers { trackers = fresh }
            trackersState = .ready
            trackerSelection.formIntersection(Set(fresh.map(\.url)))
        } catch is CancellationError {
        } catch {
            trackersState = state(for: error)
        }
    }

    func loadPeers() async {
        guard let service else { return }
        do {
            let fresh = try await service.peers(taskID: taskID)
                .sorted { ($0.downloadRate ?? 0) + ($0.uploadRate ?? 0) > ($1.downloadRate ?? 0) + ($1.uploadRate ?? 0) }
            if fresh != peers { peers = fresh }
            peersState = .ready
        } catch is CancellationError {
        } catch {
            peersState = state(for: error)
        }
    }

    func loadSettings() async {
        guard let service else { return }
        do {
            let loaded = try await service.settings(taskID: taskID)
            settings = loaded
            draft = loaded
            settingsState = .ready
        } catch is CancellationError {
        } catch {
            settingsState = state(for: error)
        }
    }

    func loadIdentity() async {
        guard let service else { return }
        do {
            identity = try await service.identity(taskID: taskID, uri: task?.uri)
            identityState = identity == nil ? .unavailable : .ready
        } catch is CancellationError {
        } catch {
            identityState = state(for: error)
        }
    }

    // MARK: Files

    /// Files matching the search, in torrent order.
    var visibleFiles: [TorrentFile] {
        let query = fileQuery.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return files }
        return files.filter { $0.name.localizedStandardContains(query) }
    }

    /// Visible files grouped by folder, folders in first-appearance order.
    var fileGroups: [(folder: String, files: [TorrentFile])] {
        var order: [String] = []
        var groups: [String: [TorrentFile]] = [:]
        for file in visibleFiles {
            if groups[file.folder] == nil { order.append(file.folder) }
            groups[file.folder, default: []].append(file)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    /// The rows arrow keys move through: folders folded shut are skipped.
    var navigableFiles: [TorrentFile] {
        fileGroups.filter { !collapsedFolders.contains($0.folder) }.flatMap(\.files)
    }

    /// Moves the selection one row, or grows it with Shift. Returns the row to
    /// scroll to, or nil when there's nothing to move through.
    func moveFileSelection(down: Bool, extending: Bool) -> Int? {
        let rows = navigableFiles
        guard !rows.isEmpty else { return nil }
        let edge = down ? rows.lastIndex { fileSelection.contains($0.index) } : rows.firstIndex { fileSelection.contains($0.index) }
        let target = rows[edge.map { min(max($0 + (down ? 1 : -1), 0), rows.count - 1) } ?? 0].index
        fileSelection = extending ? fileSelection.union([target]) : [target]
        return target
    }

    /// Space: skips the selected files, or chooses them all if any is skipped.
    func toggleSelectedFiles() -> Bool {
        guard !fileSelection.isEmpty else { return false }
        let allWanted = files.filter { fileSelection.contains($0.index) }.allSatisfy(\.wanted)
        setWanted(!allWanted, indexes: fileSelection.sorted())
        return true
    }

    var wantedCount: Int { files.filter(\.wanted).count }
    var wantedSize: Int64 { files.filter(\.wanted).compactMap(\.size).reduce(0, +) }

    func setWanted(_ wanted: Bool, indexes: [Int]) {
        apply(indexes: indexes) { $0.wanted = wanted } call: { service, id in
            try await service.setFiles(taskID: id, indexes: indexes, wanted: wanted)
        }
    }

    func setPriority(_ priority: TorrentFilePriority, indexes: [Int]) {
        apply(indexes: indexes) { $0.priority = priority } call: { service, id in
            try await service.setFiles(taskID: id, indexes: indexes, priority: priority)
        }
    }

    /// Changes files at once and sends the change; a failure restores them.
    private func apply(indexes: [Int], change: (inout TorrentFile) -> Void,
                       call: @escaping @Sendable (TorrentService, String) async throws -> Void) {
        guard let service, !indexes.isEmpty else { return }
        let before = files
        let targets = Set(indexes)
        for position in files.indices where targets.contains(files[position].index) { change(&files[position]) }
        let id = taskID
        Task {
            do {
                try await call(service, id)
                await loadFiles()
            } catch {
                files = before
                app?.report(error.asDSMError, context: "changing the torrent’s files")
            }
        }
    }

    // MARK: Trackers

    func addTrackers(from text: String) {
        let urls = TorrentDetailStore.trackerURLs(in: text).filter { url in !trackers.contains { $0.url == url } }
        isAddingTrackers = false
        guard let service, !urls.isEmpty else { return }
        let id = taskID
        Task {
            do {
                try await service.addTrackers(taskID: id, urls: urls)
                await loadTrackers()
            } catch {
                app?.report(error.asDSMError, context: "adding trackers")
            }
        }
    }

    func removeSelectedTrackers() {
        let urls = trackers.map(\.url).filter { trackerSelection.contains($0) }
        guard let service, !urls.isEmpty else { return }
        trackerSelection = []
        let id = taskID
        Task {
            do {
                try await service.removeTrackers(taskID: id, urls: urls)
                await loadTrackers()
            } catch {
                app?.report(error.asDSMError, context: "removing trackers")
            }
        }
    }

    /// Tracker URLs from pasted text: one per line (or separated by spaces),
    /// keeping only http, https and udp announce addresses.
    nonisolated static func trackerURLs(in text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0.isWhitespace || $0 == "," }).compactMap { part in
            let candidate = String(part).trimmingCharacters(in: .whitespaces)
            guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
                  ["http", "https", "udp"].contains(scheme), url.host() != nil, seen.insert(candidate).inserted else { return nil }
            return candidate
        }
    }

    // MARK: Options

    var hasUnsavedSettings: Bool { settings != nil && draft != settings }

    func saveSettings() {
        guard let service, hasUnsavedSettings else { return }
        isSaving = true
        let id = taskID
        let values = draft
        Task {
            defer { isSaving = false }
            do {
                try await service.save(values, taskID: id)
                await loadSettings()
            } catch {
                app?.report(error.asDSMError, context: "saving the torrent’s settings")
            }
        }
    }

    func revertSettings() {
        if let settings { draft = settings }
    }

    // MARK: Actions

    func copy(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = label
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == label { copied = nil }
        }
    }

    func pauseOrResume() {
        guard let task, let downloads else { return }
        if task.status.isPausable { downloads.perform("pause", ids: [task.id]) }
        else if task.status.isResumable { downloads.perform("resume", ids: [task.id]) }
    }

    /// Asks in the main window, where Downloads shows the remove dialog.
    func requestRemove() {
        guard let app, let downloads else { return }
        app.section = .downloads
        downloads.selection = [taskID]
        downloads.requestDelete()
        app.openMainWindow?()
    }

    func showInFiles() {
        guard let app, let destination = task?.destination else { return }
        app.section = .files
        app.files?.navigate(to: "/" + destination)
        app.openMainWindow?()
    }
}
