import Foundation
import Observation

struct DownloadDeleteRequest: Identifiable, Equatable {
    let id = UUID()
    var taskIDs: [String]
    var titles: [String]
    var nasName: String
    /// Whether NAS Guy can also remove the downloaded files (File Station
    /// available and every task has a known destination).
    var canDeleteData: Bool
    var deleteData = false
}

/// Result of an Add Download submission, per source.
struct AddDownloadResult: Equatable {
    var succeeded: [String]
    var failed: [(source: String, message: String)]

    static func == (lhs: AddDownloadResult, rhs: AddDownloadResult) -> Bool {
        lhs.succeeded == rhs.succeeded && lhs.failed.map(\.source) == rhs.failed.map(\.source)
    }
}

/// Download Station state for one connection, with a single adaptive
/// polling loop (never one timer per row).
@MainActor
@Observable
final class DownloadStore {
    @ObservationIgnored private(set) weak var app: AppStore?
    @ObservationIgnored let connection: NASConnection
    private var service: DownloadStationService { connection.downloads }
    /// The torrent detail APIs on the same connection.
    var torrentService: TorrentService { TorrentService(caller: connection.downloads.caller) }

    private(set) var tasks: [DownloadTask] = []
    private(set) var hasLoaded = false
    private(set) var isRefreshing = false
    private(set) var loadError: ErrorPresentation?
    private(set) var lastUpdated: Date?
    /// Total download speed at each recent poll, oldest first (in memory only).
    private(set) var rateHistory: [Double] = []
    /// Total upload speed at each recent poll, oldest first (in memory only).
    private(set) var uploadRateHistory: [Double] = []
    var filter: DownloadFilter = .all
    var searchText = ""
    var sortOrder: [KeyPathComparator<DownloadTask>] = [KeyPathComparator(\DownloadTask.sortCreated, order: .reverse)]
    var selection: Set<DownloadTask.ID> = []
    var isAddingDownload = false
    var isEditingSettings = false
    var isChoosingDestination = false
    /// Speed limits, schedule and default folder, once read.
    var serverSettings: DownloadServerSettings?
    /// What was dropped on the sidebar's drop zone, for the Add Download sheet to start with.
    var droppedTorrent: URL?
    var droppedLinks = ""
    var deleteRequest: DownloadDeleteRequest?
    var defaultDestination: String?
    private(set) var pendingIDs: Set<String> = []

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// Open torrent windows; while any is open, tasks refresh as if Downloads were showing.
    @ObservationIgnored private var detailWindows = 0

    func detailWindowOpened() { detailWindows += 1; visibilityChanged() }
    func detailWindowClosed() { detailWindows = max(0, detailWindows - 1); visibilityChanged() }
    @ObservationIgnored private var paused = false

    init(app: AppStore, connection: NASConnection) {
        self.app = app
        self.connection = connection
    }

    var availability: FeatureAvailability { connection.capabilities.downloads }
    var isAvailable: Bool { availability.isAvailable }
    private var isLinkUsable: Bool { app?.linkState == .connected }

    // MARK: Derived

    var visibleTasks: [DownloadTask] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return tasks
            .filter { filter.includes($0.status) }
            .filter { query.isEmpty || $0.title.lowercased().contains(query) || ($0.destination?.lowercased().contains(query) ?? false) }
            .sorted(using: sortOrder)
    }

    func count(for filter: DownloadFilter) -> Int {
        tasks.filter { filter.includes($0.status) }.count
    }

    /// Same definition as the Active filter, so the sidebar badge matches it.
    var activeCount: Int { count(for: .active) }
    var anyActive: Bool { tasks.contains { $0.status.isActive } }
    var selectedTasks: [DownloadTask] { tasks.filter { selection.contains($0.id) } }
    var canPause: Bool { isLinkUsable && selectedTasks.contains { $0.status.isPausable && !pendingIDs.contains($0.id) } }
    var canResume: Bool { isLinkUsable && selectedTasks.contains { $0.status.isResumable && !pendingIDs.contains($0.id) } }
    var canDelete: Bool { isLinkUsable && !selection.isEmpty && selection.isDisjoint(with: pendingIDs) }
    var canAdd: Bool { isLinkUsable && isAvailable }

    /// "2 downloading · 31 seeding · 1 paused", leaving out zero counts.
    var statusBreakdown: String {
        let groups: [(String, (DownloadTaskStatus) -> Bool)] = [
            ("downloading", { [.downloading, .finishing, .hashChecking, .extracting].contains($0) }),
            ("waiting", { $0 == .waiting || $0 == .fileHostingWaiting }),
            ("seeding", { $0 == .seeding }),
            ("paused", { $0 == .paused }),
            ("failed", { $0 == .error }),
        ]
        return groups.compactMap { name, test in
            let count = tasks.filter { test($0.status) }.count
            return count > 0 ? "\(count.formatted()) \(name)" : nil
        }.joined(separator: ", ")
    }

    /// How many tasks are receiving or sending data right now (the meters' odometers).
    var downloadingNowCount: Int { tasks.filter { ($0.downloadRate ?? 0) > 0 }.count }
    var uploadingNowCount: Int { tasks.filter { ($0.uploadRate ?? 0) > 0 }.count }

    /// Task counts for the summary beside the meters, grouped as in
    /// `statusBreakdown` (the subtitle).
    var statusCounts: (downloading: Int, waiting: Int, seeding: Int, paused: Int, failed: Int) {
        var counts = (downloading: 0, waiting: 0, seeding: 0, paused: 0, failed: 0)
        for task in tasks {
            switch task.status {
            case .seeding: counts.seeding += 1
            case .paused: counts.paused += 1
            case .error: counts.failed += 1
            case .downloading, .finishing, .hashChecking, .extracting: counts.downloading += 1
            case .waiting, .fileHostingWaiting: counts.waiting += 1
            default: break
            }
        }
        return counts
    }

    /// Everything uploaded divided by everything downloaded, or nil before
    /// anything has been downloaded.
    var shareRatio: Double? {
        let down = tasks.compactMap(\.downloaded).reduce(0, +)
        guard down > 0 else { return nil }
        return Double(tasks.compactMap(\.uploaded).reduce(0, +)) / Double(down)
    }

    var aggregateDownloadRate: Double { tasks.compactMap(\.downloadRate).reduce(0, +) }
    var aggregateUploadRate: Double { tasks.compactMap(\.uploadRate).reduce(0, +) }

    // MARK: Polling

    func start() {
        guard isAvailable, pollTask == nil else { return }
        paused = false
        pollTask = Task { [weak self] in await self?.pollLoop() }
        Task { [weak self] in
            guard let self else { return }
            self.defaultDestination = await self.service.defaultDestination()
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    func pause() {
        paused = true
        stop()
    }

    func resume() {
        paused = false
        guard isAvailable, isLinkUsable else { return }
        stop()
        pollTask = Task { [weak self] in await self?.pollLoop() }
    }

    /// Called when Downloads becomes visible or hidden so the cadence adapts at once.
    func visibilityChanged() {
        guard !paused else { return }
        resume()
    }

    /// Adaptive interval: twice a second while visible with moving tasks (so the
    /// meters show every rise and dip DSM reports), slower when
    /// hidden, and suspended to a slow heartbeat while the app is inactive.
    var pollInterval: Duration {
        guard let app else { return .seconds(30) }
        let visible = app.section == .downloads || detailWindows > 0
        if !app.isAppActive { return .seconds(30) }
        if visible && anyActive { return .milliseconds(500) }
        if visible { return .seconds(4) }
        return .seconds(15)
    }

    private func pollLoop() async {
        while !Task.isCancelled {
            await fetch()
            try? await Task.sleep(for: pollInterval)
        }
    }

    func refresh() {
        stop()
        pollTask = Task { [weak self] in await self?.pollLoop() }
    }

    private func fetch() async {
        guard isLinkUsable else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let fresh = try await service.listTasks()
            try Task.checkCancellation()
            // Polls usually return what's already on screen; only assign
            // what changed so the table and sidebar badge don't redraw.
            if tasks != fresh { tasks = fresh }
            if !hasLoaded { hasLoaded = true }
            if loadError != nil { loadError = nil }
            lastUpdated = .now
            rateHistory.append(aggregateDownloadRate)
            if rateHistory.count > 180 { rateHistory.removeFirst(rateHistory.count - 180) }
            uploadRateHistory.append(aggregateUploadRate)
            if uploadRateHistory.count > 180 { uploadRateHistory.removeFirst(uploadRateHistory.count - 180) }
            let ids = Set(fresh.map(\.id))
            if !selection.isSubset(of: ids) { selection.formIntersection(ids) }
            if !pendingIDs.isSubset(of: ids) { pendingIDs.formIntersection(ids) }
        } catch {
            let mapped = error.asDSMError
            guard !mapped.isCancellation else { return }
            hasLoaded = true
            loadError = mapped.presentation
            app?.report(mapped, context: "refreshing downloads")
        }
    }

    // MARK: Actions

    func pauseAll() { perform("pause", ids: tasks.filter { $0.status.isPausable }.map(\.id)) }
    func resumeAll() { perform("resume", ids: tasks.filter { $0.status.isResumable }.map(\.id)) }
    var canPauseAll: Bool { isLinkUsable && tasks.contains { $0.status.isPausable } }
    var canResumeAll: Bool { isLinkUsable && tasks.contains { $0.status.isResumable } }
    var finishedTasks: [DownloadTask] { tasks.filter { $0.status == .finished } }
    /// Asks to remove every finished (not seeding) task; files stay on the NAS
    /// unless the sheet's option is chosen.
    func requestRemoveFinished() {
        let ids = Set(finishedTasks.map(\.id))
        guard !ids.isEmpty else { return }
        selection = ids
        requestDelete()
    }

    func pauseSelected() { perform("pause", ids: selectedTasks.filter { $0.status.isPausable }.map(\.id)) }
    func resumeSelected() { perform("resume", ids: selectedTasks.filter { $0.status.isResumable }.map(\.id)) }

    func perform(_ action: String, ids: [String]) {
        let ids = ids.filter { !pendingIDs.contains($0) }
        guard !ids.isEmpty else { return }
        pendingIDs.formUnion(ids)
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = action == "pause" ? try await self.service.pause(ids: ids) : try await self.service.resume(ids: ids)
                if !result.failedIDs.isEmpty {
                    self.app?.post(Banner(style: .warning, title: "\(result.failedIDs.count) task\(result.failedIDs.count == 1 ? "" : "s") couldn’t be \(action == "pause" ? "paused" : "resumed")"))
                }
            } catch {
                self.app?.report(error.asDSMError, context: action == "pause" ? "pausing downloads" : "resuming downloads")
            }
            self.pendingIDs.subtract(ids)
            self.refresh()
        }
    }

    /// Asks for confirmation unless every selected task is complete and the
    /// user turned confirmations off for completed tasks.
    func requestDelete() {
        let targets = selectedTasks
        guard !targets.isEmpty else { return }
        let filesAvailable = connection.capabilities.files.isAvailable
        let request = DownloadDeleteRequest(taskIDs: targets.map(\.id), titles: targets.map(\.title), nasName: connection.profile.displayName,
                                            canDeleteData: filesAvailable && targets.allSatisfy { $0.destination != nil && Self.isSafeTitle($0.title) })
        let allComplete = targets.allSatisfy { $0.status == .finished || $0.status == .seeding }
        if allComplete, app?.settings.confirmDeleteCompletedDownloads == false {
            confirmDelete(request)
        } else {
            deleteRequest = request
        }
    }

    func confirmDelete(_ request: DownloadDeleteRequest) {
        deleteRequest = nil
        let targets = tasks.filter { request.taskIDs.contains($0.id) }
        pendingIDs.formUnion(request.taskIDs)
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.service.delete(ids: request.taskIDs)
                self.selection.subtract(result.succeededIDs)
                if !result.failedIDs.isEmpty {
                    self.app?.post(Banner(style: .warning, title: "\(result.failedIDs.count) task\(result.failedIDs.count == 1 ? "" : "s") couldn’t be removed"))
                }
                if request.deleteData, request.canDeleteData {
                    let removed = targets.filter { result.succeededIDs.contains($0.id) }
                    await self.deleteDownloadedData(for: removed)
                }
            } catch {
                self.app?.report(error.asDSMError, context: "removing downloads")
            }
            self.pendingIDs.subtract(request.taskIDs)
            self.refresh()
        }
    }

    nonisolated static func isSafeTitle(_ title: String) -> Bool {
        !title.isEmpty && !title.contains("/") && title != "." && title != ".."
    }

    /// Removes the files a task downloaded, via File Station, only after
    /// confirming they exist at the task's destination.
    private func deleteDownloadedData(for tasks: [DownloadTask]) async {
        let files = connection.files
        let candidates = tasks.compactMap { task -> String? in
            guard let destination = DownloadStationService.normalizedDestination(task.destination), Self.isSafeTitle(task.title) else { return nil }
            return "/" + destination + "/" + task.title
        }
        guard !candidates.isEmpty else { return }
        do {
            let existing = try await files.info(paths: candidates).map(\.path)
            guard !existing.isEmpty else {
                app?.post(Banner(style: .info, title: "No downloaded files were found to delete"))
                return
            }
            let taskID = try await files.startDelete(paths: existing)
            for _ in 0..<120 {
                try await Task.sleep(for: .milliseconds(500))
                let status = try await files.deleteStatus(taskID: taskID)
                if status.finished {
                    if status.failedPaths.isEmpty {
                        app?.post(Banner(style: .success, title: "Deleted downloaded files for \(existing.count) task\(existing.count == 1 ? "" : "s")"))
                    } else {
                        app?.post(Banner(style: .warning, title: "Some downloaded files couldn’t be deleted"))
                    }
                    app?.files?.refreshIfShowing(Set(existing.map(RemotePath.parent(of:))))
                    return
                }
            }
        } catch {
            app?.report(error.asDSMError, context: "deleting downloaded files")
        }
    }

    /// Submits links and/or a torrent file. Each source is created separately
    /// so one failure doesn't hide the others.
    func addDownloads(links: [String], torrent: URL?, destination: String?, startImmediately: Bool) async -> AddDownloadResult {
        let before = Set(tasks.map(\.id))
        var succeeded: [String] = []
        var failed: [(String, String)] = []
        if !links.isEmpty {
            for (link, error) in await service.createTasks(links: links, destination: destination) {
                if let error {
                    failed.append((Self.displayName(for: link), error.presentation.message))
                } else {
                    succeeded.append(link)
                }
            }
        }
        if let torrent {
            let accessed = torrent.startAccessingSecurityScopedResource()
            defer { if accessed { torrent.stopAccessingSecurityScopedResource() } }
            do {
                try await service.createTask(torrentFile: torrent, destination: destination)
                succeeded.append(torrent.lastPathComponent)
            } catch {
                let mapped = error.asDSMError
                let message = switch mapped {
                case .malformedResponse(DownloadStationService.torrentTooLarge): "The torrent file is larger than 10 MB."
                case .malformedResponse: "Download Station didn’t accept this torrent file."
                default: mapped.presentation.message
                }
                failed.append((torrent.lastPathComponent, message))
            }
        }
        if let destination = DownloadStationService.normalizedDestination(destination) {
            app?.connections.rememberDestination("/" + destination)
        }
        if !startImmediately, !succeeded.isEmpty {
            await pauseNewTasks(excluding: before)
        }
        refresh()
        return AddDownloadResult(succeeded: succeeded, failed: failed)
    }

    /// Download Station's documented API has no "add paused" option, so new
    /// tasks are paused as soon as they appear in the task list.
    private func pauseNewTasks(excluding existing: Set<String>) async {
        for _ in 0..<5 {
            guard let fresh = try? await service.listTasks() else { return }
            let newIDs = fresh.map(\.id).filter { !existing.contains($0) }
            if !newIDs.isEmpty {
                _ = try? await service.pause(ids: newIDs)
                return
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    /// Short, non-sensitive label for a link in results (no query strings).
    nonisolated static func displayName(for link: String) -> String {
        if link.lowercased().hasPrefix("magnet:") {
            if let components = URLComponents(string: link), let name = components.queryItems?.first(where: { $0.name == "dn" })?.value {
                return name
            }
            return "Magnet link"
        }
        guard let url = URL(string: link) else { return "Link" }
        let last = url.lastPathComponent
        return last.isEmpty || last == "/" ? (url.host() ?? "Link") : last
    }
}

extension DownloadTask {
    var sortTitle: String { title.lowercased() }
    var sortStatus: String { status.title }
    var sortProgress: Double { progress ?? -1 }
    var sortSize: Int64 { size ?? -1 }
    var sortDownloadRate: Double { downloadRate ?? -1 }
    var sortUploadRate: Double { uploadRate ?? -1 }
    var sortRatio: Double { shareRatio ?? -1 }
    var sortETA: Double { eta ?? .greatestFiniteMagnitude }
    var sortDestination: String { destination ?? "" }
    /// Uploaded ÷ size, for torrents.
    var shareRatio: Double? {
        guard let uploaded, let size, size > 0 else { return nil }
        return Double(uploaded) / Double(size)
    }
    /// The faster of the two directions, for the Speed column.
    var currentSpeed: Double { max(downloadRate ?? 0, uploadRate ?? 0) }
    var sortSpeed: Double { currentSpeed }
    var sortCreated: Date { createdAt ?? .distantPast }
}
