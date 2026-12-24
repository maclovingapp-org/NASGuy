import AppKit
import Foundation
import Observation

/// Pending decisions and sheets for the Files section.
struct DeleteRequest: Identifiable, Equatable {
    let id = UUID()
    var paths: [String]
    var names: [String]
    var nasName: String
}

struct ShareRequest: Identifiable, Equatable {
    let id = UUID()
    var paths: [String]
    var names: [String]
    var options: ShareLinkOptions
    var links: [ShareLink] = []
    var error: ErrorPresentation?
    var isWorking = false
}

struct CopyMoveRequest: Identifiable, Equatable {
    let id = UUID()
    var paths: [String]
    var move: Bool
}

struct ConflictPrompt: Identifiable, Equatable {
    enum Context: Equatable {
        case upload
        case download
        case copyMove(move: Bool)
    }

    let id = UUID()
    var context: Context
    var names: [String]

    var title: String {
        let subject = names.count == 1 ? "“\(names[0])” already exists" : "\(names.count) items already exist"
        switch context {
        case .upload, .copyMove: return subject + " in this folder on the NAS"
        case .download: return subject + " in the download folder"
        }
    }

    /// Download conflicts offer Replace / Keep Both / Cancel; server-side
    /// operations offer Replace / Skip / Cancel.
    var options: [ConflictResolution] {
        switch context {
        case .download: [.replace, .keepBoth]
        case .upload: [.replace, .keepBoth, .skip]
        case .copyMove: [.replace, .skip]
        }
    }
}

/// Items copied or cut with ⌘C / ⌘X, pasted with ⌘V.
struct FileClipboard: Equatable {
    var paths: [String]
    var isCut: Bool
}

/// State and behavior for the Files section of one connection.
@MainActor
@Observable
final class FileBrowserStore {
    @ObservationIgnored private(set) weak var app: AppStore?
    /// The window's undo manager, for Undo and Redo of moves, renames and new folders.
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored let connection: NASConnection
    /// Hands local copies to an app (the files' own when nil). Replaced for sample data and tests.
    @ObservationIgnored var opener: @MainActor ([URL], URL?) async throws -> Void = LocalCopies.open
    var files: FileStationService { connection.files }

    // MARK: Location

    private(set) var currentPath = RemotePath.root
    private(set) var backStack: [String] = []
    private(set) var forwardStack: [String] = []

    var isAtRoot: Bool { currentPath == RemotePath.root }
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var canGoUp: Bool { !isAtRoot }
    var currentName: String { isAtRoot ? "Shared Folders" : RemotePath.lastComponent(currentPath) }

    // MARK: Listing

    struct Paging: Equatable, Sendable {
        var directoriesTotal: Int?
        var directoriesLoaded = 0
        var filesTotal: Int?
        var filesLoaded = 0
        var combinedTotal: Int?
        var combinedLoaded = 0
        var foldersFirst = true

        var total: Int? {
            if !foldersFirst { return combinedTotal }
            guard let directoriesTotal else { return nil }
            return directoriesTotal + (filesTotal ?? 0)
        }

        var hasMore: Bool {
            if !foldersFirst { return combinedLoaded < (combinedTotal ?? 0) }
            guard let directoriesTotal else { return false }
            if directoriesLoaded < directoriesTotal { return true }
            guard let filesTotal else { return true }
            return filesLoaded < filesTotal
        }
    }

    private(set) var items: [RemoteFile] = [] {
        didSet { listVersion &+= 1 }
    }
    /// Folders opened in place with their disclosure triangle (list view), and
    /// what's in them. Kept while browsing, so a folder is as you left it.
    private(set) var expandedPaths: Set<String> = [] {
        didSet { listVersion &+= 1 }
    }
    private(set) var childItems: [String: [RemoteFile]] = [:] {
        didSet { listVersion &+= 1 }
    }
    @ObservationIgnored private var childTasks: [String: Task<Void, Never>] = [:]
    /// Folder sizes worked out by the NAS when asked for.
    var folderSizes: [String: FolderSize] = [:]
    /// Folders pinned to the sidebar, for this NAS.
    var favorites: [String] = [] {
        didSet { UserDefaults.standard.set(favorites, forKey: Self.favoritesKey(connection.profile.id)) }
    }
    var isGoingToFolder = false
    /// The details panel, shown or hidden with Get Info (⌘I).
    var showsInfo = UserDefaults.standard.object(forKey: "files.showsInfo") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsInfo, forKey: "files.showsInfo") }
    }
    private(set) var paging = Paging()
    /// Items being moved away or deleted. They leave the list at once and come
    /// back if the NAS refuses.
    private(set) var leaving: Set<String> = []
    /// Those that are gone for good, until the folder has been read again.
    @ObservationIgnored private var settling: Set<String> = []
    @ObservationIgnored private var lastLoaded = Date.distantPast
    /// Where each folder was scrolled to, for coming back to it.
    @ObservationIgnored var scrollOffsets: [String: CGFloat] = [:]
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var loadError: ErrorPresentation?
    private(set) var hasLoadedOnce = false
    var sort = FileSort() {
        didSet { if sort != oldValue { reload(preserveSelection: true) } }
    }
    var selection: Set<RemoteFile.ID> = [] {
        didSet { if selection != oldValue { schedulePrefetch(); followSelectionInQuickLook() } }
    }
    var renamingID: RemoteFile.ID?
    var renameText = ""
    nonisolated static let pageSize = 500
    /// The most items one refresh reads at once.
    nonisolated static let refreshLimit = 10_000

    // MARK: Search

    var searchText = "" {
        didSet { if searchText != oldValue { updateSearch() } }
    }
    var searchScope: SearchScope = .currentFolder {
        didSet { if searchScope != oldValue { updateSearch() } }
    }
    private(set) var searchResults: [RemoteFile]? {
        didSet { listVersion &+= 1 }
    }
    private(set) var searchTotal = 0
    private(set) var isSearching = false
    private(set) var searchFinished = false
    private(set) var searchError: ErrorPresentation?
    private(set) var searchHasMore = false
    private(set) var sharePaths: [String] = []
    /// Free space by shared folder path, where the NAS reports it.
    private(set) var shareFreeBytes: [String: Int64] = [:]

    var isSearchActive: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }
    var displayedItems: [RemoteFile] { isSearchActive ? (searchResults ?? []) : items }
    /// Every item that can be selected: the folder's own, and those of folders
    /// expanded in place, in the order they're listed.
    var listedItems: [RemoteFile] {
        guard !isSearchActive, !expandedPaths.isEmpty else { return displayedItems }
        if let cache = treeCache, cache.version == listVersion { return cache.items }
        var result: [RemoteFile] = []
        func add(_ list: [RemoteFile]) {
            for item in list {
                result.append(item)
                if item.isDirectory, expandedPaths.contains(item.path), let children = childItems[item.path] { add(children) }
            }
        }
        add(items)
        treeCache = (listVersion, result)
        return result
    }
    @ObservationIgnored private var treeCache: (version: Int, items: [RemoteFile])?

    // MARK: Operations & prompts

    private(set) var operations: [FileOperation] = []
    var conflictPrompt: ConflictPrompt?
    var deleteRequest: DeleteRequest?
    var shareRequest: ShareRequest?
    var copyMoveRequest: CopyMoveRequest?
    private(set) var clipboard: FileClipboard?
    /// What Quick Look is showing, and its local copy once that's ready.
    private(set) var quickLookItem: RemoteFile?
    private(set) var quickLookURL: URL?
    private(set) var previewingPath: String?

    /// Recently viewed folder listings, shown immediately on revisit while a
    /// fresh copy loads, plus fetches already under way (a prefetch started
    /// on selection is picked up by the open that usually follows).
    @ObservationIgnored private var listingCache: [ListingKey: Listing] = [:]
    @ObservationIgnored private var listingOrder: [ListingKey] = []
    @ObservationIgnored private var listingFetches: [ListingKey: Task<Listing, Error>] = [:]
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    static let listingCacheCapacity = 40
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var pageTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    /// Runs once an operation finishes without problems (it registers Undo).
    @ObservationIgnored private var successHandlers: [UUID: () -> Void] = [:]
    @ObservationIgnored var operationTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let searchCoordinator = SearchCoordinator()
    @ObservationIgnored private var pendingConflictAction: ((ConflictResolution?) -> Void)?
    @ObservationIgnored var pendingSelectionPath: String?
    @ObservationIgnored private var scopedURLs: [URL] = []
    /// DEBUG launch-argument action ("delete", "share") run once the listing loads.
    @ObservationIgnored var debugActionAfterLoad: String?

    init(app: AppStore, connection: NASConnection) {
        self.app = app
        self.connection = connection
        if app.environment.isFixture { opener = { _, _ in } }
        RemoteDragExporter.register(.init(connectionID: connection.profile.id, files: connection.files))
        paging.foldersFirst = app.settings.foldersFirst
        favorites = UserDefaults.standard.stringArray(forKey: Self.favoritesKey(connection.profile.id)) ?? []
        if app.settings.filesStartLocation == .lastFolder, let last = app.connections.lastVisitedFolders[connection.profile.id] {
            currentPath = last
        }
    }

    // MARK: Capabilities

    var availability: FeatureAvailability { connection.capabilities.files }
    var canUpload: Bool { availability == .available && !isAtRoot && !isSearchActive && isLinkUsable }
    var canCreateFolder: Bool { availability.isAvailable && !isAtRoot && !isSearchActive && isLinkUsable }
    var supportsSharing: Bool { connection.capabilities.negotiatedVersions[FileStationService.API.sharing] != nil }
    var isLinkUsable: Bool { app?.linkState == .connected }

    var selectedItems: [RemoteFile] {
        let list = listedItems
        let selection = selection
        guard !selection.isEmpty else { return [] }
        // A small selection in a long folder: look the items up instead of
        // scanning every row. The selection bar, inspector and menu checks
        // ask for this several times per redraw. Results keep list order.
        guard selection.count * 8 < list.count else { return list.filter { selection.contains($0.id) } }
        let index = displayedIndex(for: list)
        return selection.compactMap { index[$0] }.sorted().map { list[$0] }
    }

    /// Changes whenever `items` or `searchResults` is replaced or edited.
    private(set) var listVersion = 0
    @ObservationIgnored private var indexCache: (version: Int, isSearch: Bool, index: [RemoteFile.ID: Int])?

    private func displayedIndex(for list: [RemoteFile]) -> [RemoteFile.ID: Int] {
        let isSearch = isSearchActive
        if let cache = indexCache, cache.version == listVersion, cache.isSearch == isSearch { return cache.index }
        var index = [RemoteFile.ID: Int](minimumCapacity: list.count)
        for (position, item) in list.enumerated() where index[item.id] == nil { index[item.id] = position }
        indexCache = (listVersion, isSearch, index)
        return index
    }

    var canModifySelection: Bool {
        !selection.isEmpty && isLinkUsable && !selectedItems.contains(where: \.isShare)
    }

    var canRename: Bool { canModifySelection && selection.count == 1 }
    var canDownload: Bool { !selection.isEmpty && isLinkUsable }
    var canShare: Bool { supportsSharing && !selection.isEmpty && isLinkUsable }
    var canPaste: Bool { clipboard != nil && !isAtRoot && !isSearchActive && isLinkUsable }

    // MARK: Lifecycle

    func start() {
        guard !hasLoadedOnce, loadTask == nil else { return }
        // Shared folders read moments ago while connecting: show them as is.
        let warmup = connection.warmup
        if isAtRoot, sort == FileSort(), warmup.isFresh, let shares = warmup.shares {
            seed(shares: shares)
            if let listing = listingCache[listingKey(for: currentPath)] {
                apply(listing)
                return
            }
        }
        reload(preserveSelection: false)
    }

    func stop() {
        loadTask?.cancel()
        pageTask?.cancel()
        previewTask?.cancel()
        childTasks.values.forEach { $0.cancel() }
        searchCoordinator.cancel()
        operationTasks.values.forEach { $0.cancel() }
        operationTasks.removeAll()
        scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        scopedURLs.removeAll()
    }

    func pause() {
        loadTask?.cancel()
        pageTask?.cancel()
        isLoading = false
        isLoadingMore = false
    }

    func resume() {
        if !hasLoadedOnce || loadError != nil { reload(preserveSelection: true) }
    }

    // MARK: Navigation

    func navigate(to path: String, recordHistory: Bool = true) {
        guard path != currentPath else { return }
        if recordHistory {
            backStack.append(currentPath)
            forwardStack.removeAll()
        }
        currentPath = path
        leaving.subtract(settling)
        settling = []
        selection.removeAll()
        renamingID = nil
        if isSearchActive { searchText = "" }
        loadError = nil
        if let cached = listingCache[listingKey(for: path)] {
            // Show the last known contents at once; `reload` refreshes them.
            items = leaving.isEmpty ? cached.items : cached.items.filter { !leaving.contains($0.path) }
            paging = cached.paging
            hasLoadedOnce = true
            if let pending = pendingSelectionPath, cached.items.contains(where: { $0.id == pending }) {
                selection = [pending]
            }
        } else {
            items = []
            paging = Paging(foldersFirst: app?.settings.foldersFirst ?? true)
            hasLoadedOnce = false
        }
        app?.connections.rememberFolder(path, for: connection.profile.id)
        syncActiveTabPath()
        reload(preserveSelection: false, reuseFetch: true)
    }

    // MARK: Tabs

    /// A place open in a Files tab: its folder, history and selection.
    struct FileTab: Identifiable, Equatable {
        let id = UUID()
        var path: String
        var backStack: [String] = []
        var forwardStack: [String] = []
        var selection: Set<RemoteFile.ID> = []

        var title: String { path == RemotePath.root ? "Shared Folders" : RemotePath.lastComponent(path) }
    }

    /// Open tabs. Only the active one is live; the others keep where they were.
    private(set) var tabs: [FileTab] = []
    private(set) var activeTabID: UUID?

    /// The tab bar shows once there are two or more tabs, as in Finder.
    var showsTabs: Bool { tabs.count > 1 }

    /// Opens `path` (or the current folder) in a new tab after the active one and switches to it.
    func openTab(_ path: String? = nil) {
        captureActiveTab()
        if tabs.isEmpty { tabs = [FileTab(path: currentPath, backStack: backStack, forwardStack: forwardStack, selection: selection)]; activeTabID = tabs[0].id }
        let tab = FileTab(path: path ?? currentPath)
        let index = tabs.firstIndex { $0.id == activeTabID }.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: index)
        restore(tab)
    }

    func selectTab(_ id: UUID) {
        guard id != activeTabID, let tab = tabs.first(where: { $0.id == id }) else { return }
        captureActiveTab()
        restore(tab)
    }

    func closeTab(_ id: UUID) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = id == activeTabID
        tabs.remove(at: index)
        if wasActive { restore(tabs[min(index, tabs.count - 1)]) }
        if tabs.count == 1 { tabs = []; activeTabID = nil }
    }

    /// Switches to the next (or previous) tab, wrapping around.
    func cycleTab(forward: Bool) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        selectTab(tabs[(index + (forward ? 1 : tabs.count - 1)) % tabs.count].id)
    }

    func moveTab(_ id: UUID, before target: UUID) {
        guard id != target, let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: from)
        let to = tabs.firstIndex { $0.id == target } ?? tabs.count
        tabs.insert(tab, at: to)
    }

    private func captureActiveTab() {
        guard let index = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        tabs[index].path = currentPath
        tabs[index].backStack = backStack
        tabs[index].forwardStack = forwardStack
        tabs[index].selection = selection
    }

    private func restore(_ tab: FileTab) {
        activeTabID = tab.id
        let selected = tab.selection
        if tab.path != currentPath {
            if let first = selected.first { pendingSelectionPath = first }
            navigate(to: tab.path, recordHistory: false)
        }
        backStack = tab.backStack
        forwardStack = tab.forwardStack
        selection = selected
    }

    /// Keeps the active tab's title in step as you browse.
    private func syncActiveTabPath() {
        guard let index = tabs.firstIndex(where: { $0.id == activeTabID }), tabs[index].path != currentPath else { return }
        tabs[index].path = currentPath
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(currentPath)
        // The folder you came out of is selected, as you left it.
        if RemotePath.parent(of: currentPath) == previous { pendingSelectionPath = currentPath }
        navigate(to: previous, recordHistory: false)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(currentPath)
        navigate(to: next, recordHistory: false)
    }

    func goUp() {
        guard !isAtRoot else { return }
        pendingSelectionPath = currentPath
        navigate(to: RemotePath.parent(of: currentPath))
    }

    /// Opens a folder here, and a file in its app.
    func open(_ item: RemoteFile) { open([item]) }

    func open(ids: Set<RemoteFile.ID>) { open(listedItems.filter { ids.contains($0.id) }) }

    /// Opens what's selected, as a double-click or ⌘O does. One folder opens
    /// here; several open in tabs. Archives are extracted beside themselves.
    func open(_ targets: [RemoteFile]) {
        let folders = targets.filter(\.isDirectory)
        if folders.count == 1, targets.count == 1 { navigate(to: folders[0].path); return }
        folders.forEach { openTab($0.path) }
        let documents = targets.filter { !$0.isDirectory }
        let archives = documents.filter { $0.isArchive && canExtract($0) }
        archives.forEach(extract)
        openInApp(documents.filter { document in !archives.contains { $0.id == document.id } })
    }

    /// Selects an item once the current listing finishes loading.
    func selectAfterLoad(_ path: String) {
        pendingSelectionPath = path
    }

    /// Shows a search result in its folder, selected.
    func reveal(_ item: RemoteFile) {
        searchText = ""
        let parent = item.parentPath
        pendingSelectionPath = item.path
        if parent == currentPath {
            reload(preserveSelection: false)
        } else {
            navigate(to: parent)
            pendingSelectionPath = item.path
        }
    }

    // MARK: Loading

    func refresh() {
        if isSearchActive { updateSearch(); return }
        reload(preserveSelection: true)
    }

    /// Loads the current folder. `reuseFetch` lets a navigation join a
    /// prefetch already in flight; explicit refreshes always ask the NAS again.
    func reload(preserveSelection: Bool, reuseFetch: Bool = false, quietly: Bool = false) {
        loadTask?.cancel()
        pageTask?.cancel()
        let path = currentPath
        let key = listingKey(for: path)
        if !preserveSelection, pendingSelectionPath == nil { selection = [] }
        // A quiet refresh only shows if something changed.
        if !quietly {
            isLoading = true
            loadError = nil
        }
        // Pages already loaded are read again along with the first, so a long folder doesn't
        // shrink to its first page (and lose its place) after every change.
        let fetch = listing(for: key, reuseInFlight: reuseFetch, showing: preserveSelection ? paging : nil)
        loadTask = Task { [weak self] in
            do {
                let listing = try await fetch.value
                guard let self, !Task.isCancelled, self.currentPath == path else { return }
                self.apply(listing)
            } catch {
                let mapped = error.asDSMError
                guard let self, !Task.isCancelled, !mapped.isCancellation, self.currentPath == path, !quietly else { return }
                self.isLoading = false
                self.hasLoadedOnce = true
                self.loadError = mapped.presentation
                if mapped == .fileNotFound, path != RemotePath.root {
                    self.loadError = ErrorPresentation(title: "This folder is no longer available",
                                                       message: "It may have been moved, renamed, or deleted.", recovery: nil)
                }
                self.app?.report(mapped, context: "listing a folder")
            }
        }
    }

    private func apply(_ full: Listing) {
        lastLoaded = .now
        // Moved or deleted for good: this listing was read afterwards.
        leaving.subtract(settling)
        settling = []
        var listing = full
        if !leaving.isEmpty { listing.items.removeAll { leaving.contains($0.path) } }
        // Unchanged contents keep the table as it is (no row churn), and
        // pages already loaded past the first survive a background refresh.
        let alreadyShowing = items.count >= listing.items.count && Array(items.prefix(listing.items.count)) == listing.items
            && paging.total == listing.paging.total
        if !alreadyShowing {
            items = listing.items
            paging = listing.paging
        }
        if let shares = listing.sharePaths {
            sharePaths = shares
            let free = Dictionary(listing.items.compactMap { item in item.freeBytes.map { (item.path, $0) } }, uniquingKeysWith: { first, _ in first })
            if free != shareFreeBytes { shareFreeBytes = free }
        }
        isLoading = false
        hasLoadedOnce = true
        refreshExpandedFolders()
        let ids = Set(listedItems.map(\.id))
        if let pending = pendingSelectionPath, ids.contains(pending) {
            selection = [pending]
            pendingSelectionPath = nil
        } else if !selection.isSubset(of: ids) {
            selection = selection.intersection(ids)
        }
        if debugActionAfterLoad == "newFolder", canCreateFolder {
            debugActionAfterLoad = nil
            newFolder()
        }
        if let action = debugActionAfterLoad, !selection.isEmpty {
            debugActionAfterLoad = nil
            switch action {
            case "delete": requestDelete()
            case "share": requestShareLinks()
            case "copyMove": requestCopyMove(move: true)
            case "rename": beginRename()
            case "quickLook": previewSelection()
            default: break
            }
        }
    }

    // MARK: Folders expanded in place

    static func favoritesKey(_ id: UUID) -> String { "files.favorites.\(id.uuidString)" }

    func expand(_ path: String) {
        expandedPaths.insert(path)
        loadChildren(of: path)
    }

    func collapse(_ path: String) {
        expandedPaths.remove(path)
        childTasks[path]?.cancel()
        childTasks[path] = nil
        // What was selected inside it isn't on screen any more.
        let ids = Set(listedItems.map(\.id))
        if !selection.isSubset(of: ids) {
            let kept = selection.intersection(ids)
            selection = kept.isEmpty ? [path] : kept
        }
    }

    private func refreshExpandedFolders() {
        guard !expandedPaths.isEmpty else { return }
        for item in listedItems where item.isDirectory && expandedPaths.contains(item.path) { loadChildren(of: item.path) }
    }

    private func loadChildren(of path: String) {
        let key = listingKey(for: path)
        if childItems[path] == nil, let cached = listingCache[key] { childItems[path] = cached.items }
        childTasks[path]?.cancel()
        let files = self.files
        let fetch = listing(for: key, reuseInFlight: true)
        childTasks[path] = Task { [weak self] in
            do {
                let first = try await fetch.value
                var all = first.items
                // A long folder: the rest of it, a page at a time.
                if first.paging.hasMore {
                    all = try await files.allItems(in: path, sort: key.sort, foldersFirst: key.foldersFirst)
                }
                guard let self, !Task.isCancelled else { return }
                if !self.leaving.isEmpty { all.removeAll { self.leaving.contains($0.path) } }
                let isNew = self.childItems[path] == nil
                if self.childItems[path] != all { self.childItems[path] = all }
                self.childTasks[path] = nil
                // Folders inside it that were left open.
                if isNew { self.refreshExpandedFolders() }
                if let pending = self.pendingSelectionPath, all.contains(where: { $0.id == pending }) {
                    self.selection = [pending]
                    self.pendingSelectionPath = nil
                }
            } catch {
                let mapped = error.asDSMError
                guard let self, !Task.isCancelled, !mapped.isCancellation else { return }
                self.childTasks[path] = nil
                self.expandedPaths.remove(path)
                self.app?.report(mapped, context: "listing a folder")
            }
        }
    }

    // MARK: Listing cache & prefetch

    struct ListingKey: Hashable, Sendable {
        var path: String
        var sort: FileSort
        var foldersFirst: Bool
    }

    struct Listing: Sendable {
        var items: [RemoteFile]
        var paging: Paging
        var sharePaths: [String]?
        var fetchedAt = Date()
    }

    private func listingKey(for path: String) -> ListingKey {
        ListingKey(path: path, sort: sort, foldersFirst: app?.settings.foldersFirst ?? true)
    }

    /// Returns the fetch for `key`, joining one in flight when allowed.
    /// Finished fetches land in the cache even if nobody is waiting anymore.
    private func listing(for key: ListingKey, reuseInFlight: Bool, showing loaded: Paging? = nil) -> Task<Listing, Error> {
        if reuseInFlight, let running = listingFetches[key] { return running }
        let files = self.files
        let task = Task<Listing, Error> { [weak self] in
            do {
                let listing = try await Self.fetchListing(key, files: files, showing: loaded)
                self?.store(listing, for: key)
                return listing
            } catch {
                self?.finishFetch(key)
                throw error
            }
        }
        listingFetches[key] = task
        return task
    }

    private func store(_ listing: Listing, for key: ListingKey) {
        finishFetch(key)
        listingCache[key] = listing
        listingOrder.removeAll { $0 == key }
        listingOrder.append(key)
        while listingOrder.count > Self.listingCacheCapacity {
            listingCache[listingOrder.removeFirst()] = nil
        }
    }

    private func finishFetch(_ key: ListingKey) {
        listingFetches[key] = nil
    }

    /// Drops cached listings for folders whose contents changed.
    private func forgetListings(_ directories: Set<String>) {
        let stale = listingCache.keys.filter { directories.contains($0.path) }
        for key in stale { listingCache[key] = nil }
        listingOrder.removeAll { directories.contains($0.path) }
    }

    /// When a single folder is selected, start loading it: opening it
    /// usually follows within a moment, and joins this fetch.
    private func schedulePrefetch() {
        prefetchTask?.cancel()
        guard selection.count == 1, let id = selection.first, isLinkUsable,
              let item = listedItems.first(where: { $0.id == id }), item.isDirectory else { return }
        let key = listingKey(for: item.path)
        if let cached = listingCache[key], Date().timeIntervalSince(cached.fetchedAt) < 20 { return }
        prefetchTask = Task { [weak self] in
            // Skip folders that are only passed over with the arrow keys.
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, !Task.isCancelled, self.listingFetches[key] == nil else { return }
            _ = self.listing(for: key, reuseInFlight: true)
        }
    }

    /// Fetches the first page of a folder. With folders first, the folder
    /// and file pages are requested together rather than one after another.
    /// `loaded` is what's on screen now, to read at least that much of it again.
    nonisolated private static func fetchListing(_ key: ListingKey, files: FileStationService, showing loaded: Paging? = nil) async throws -> Listing {
        func limit(_ count: Int?) -> Int { min(max(pageSize, count ?? 0), refreshLimit) }
        var paging = Paging(foldersFirst: key.foldersFirst)
        if key.path == RemotePath.root {
            let page = try await files.listShares(offset: 0, limit: pageSize, sort: key.sort)
            paging.foldersFirst = false
            paging.combinedTotal = page.total
            paging.combinedLoaded = page.items.count
            return Listing(items: page.items, paging: paging, sharePaths: page.items.map(\.path))
        }
        guard key.foldersFirst else {
            let page = try await files.list(folder: key.path, offset: 0, limit: limit(loaded?.combinedLoaded), sort: key.sort, filter: .all)
            paging.combinedTotal = page.total
            paging.combinedLoaded = page.items.count
            return Listing(items: page.items, paging: paging)
        }
        async let directoriesPage = files.list(folder: key.path, offset: 0, limit: limit(loaded?.directoriesLoaded), sort: key.sort, filter: .directories)
        async let filesPage = files.list(folder: key.path, offset: 0, limit: limit(loaded?.filesLoaded), sort: key.sort, filter: .files)
        let directories = try await directoriesPage
        var items = directories.items
        paging.directoriesTotal = directories.total
        paging.directoriesLoaded = directories.items.count
        if directories.items.count >= directories.total {
            // Files follow folders only once every folder is shown.
            let filesResult = try await filesPage
            items += filesResult.items
            paging.filesTotal = filesResult.total
            paging.filesLoaded = filesResult.items.count
        }
        return Listing(items: items, paging: paging)
    }

    /// Seeds the root listing with shares read while connecting.
    func seed(shares page: FileListPage) {
        var paging = Paging(foldersFirst: false)
        paging.combinedTotal = page.total
        paging.combinedLoaded = page.items.count
        store(Listing(items: page.items, paging: paging, sharePaths: page.items.map(\.path)),
              for: ListingKey(path: RemotePath.root, sort: FileSort(), foldersFirst: app?.settings.foldersFirst ?? true))
    }

    /// Loads the next server page (folders first, then files).
    func loadMore() {
        guard paging.hasMore, !isLoadingMore, !isLoading, !isSearchActive else { return }
        let path = currentPath
        let sort = self.sort
        var paging = self.paging
        isLoadingMore = true
        pageTask = Task { [weak self] in
            guard let self else { return }
            do {
                var more: [RemoteFile] = []
                if path == RemotePath.root {
                    let page = try await self.files.listShares(offset: paging.combinedLoaded, limit: Self.pageSize, sort: sort)
                    more = page.items
                    paging.combinedLoaded += page.items.count
                    paging.combinedTotal = page.total
                } else if !paging.foldersFirst {
                    let page = try await self.files.list(folder: path, offset: paging.combinedLoaded, limit: Self.pageSize, sort: sort, filter: .all)
                    more = page.items
                    paging.combinedLoaded += page.items.count
                    paging.combinedTotal = page.total
                } else if let directoriesTotal = paging.directoriesTotal, paging.directoriesLoaded < directoriesTotal {
                    let page = try await self.files.list(folder: path, offset: paging.directoriesLoaded, limit: Self.pageSize, sort: sort, filter: .directories)
                    more = page.items
                    paging.directoriesLoaded += page.items.count
                    paging.directoriesTotal = page.total
                    if page.items.isEmpty { paging.directoriesTotal = paging.directoriesLoaded }
                } else {
                    let page = try await self.files.list(folder: path, offset: paging.filesLoaded, limit: Self.pageSize, sort: sort, filter: .files)
                    more = page.items
                    paging.filesLoaded += page.items.count
                    paging.filesTotal = page.total
                    if page.items.isEmpty { paging.filesTotal = paging.filesLoaded }
                }
                try Task.checkCancellation()
                guard self.currentPath == path else { return }
                let existing = Set(self.items.map(\.id))
                self.items += more.filter { !existing.contains($0.id) }
                self.paging = paging
                self.isLoadingMore = false
            } catch {
                let mapped = error.asDSMError
                self.isLoadingMore = false
                self.app?.report(mapped, context: "loading more items")
            }
        }
    }

    /// Refreshes only when one of the changed directories is on screen.
    func refreshIfShowing(_ directories: Set<String>) {
        forgetListings(directories)
        if isAtRoot, directories.contains(where: { RemotePath.parent(of: $0) == RemotePath.root }) { forgetListings([RemotePath.root]) }
        if directories.contains(currentPath) || (isAtRoot && directories.contains(where: { RemotePath.parent(of: $0) == RemotePath.root })) {
            reload(preserveSelection: true)
        }
        for path in directories where path != currentPath && expandedPaths.contains(path) { loadChildren(of: path) }
        for path in directories { folderSizes = folderSizes.filter { !RemotePath.isWithin(path, ancestor: $0.key) } }
    }

    // MARK: Folder & rename

    func createFolder(named rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else {
            app?.report(.invalidName, context: "creating a folder")
            return
        }
        let parent = currentPath
        Task { [weak self] in
            guard let self else { return }
            do {
                let folder = try await self.files.createFolder(in: parent, name: name)
                self.registerNewFolderUndo(folder.path)
                guard self.currentPath == parent else { self.forgetListings([parent]); return }
                self.insert(folder)
                self.selection = [folder.id]
                self.refreshIfShowing([parent])
            } catch {
                self.app?.report(error.asDSMError, context: "creating a folder")
            }
        }
    }

    /// Finder's New Folder: "untitled folder" appears, ready to be named.
    func newFolder() {
        guard canCreateFolder else { return }
        let parent = currentPath
        let name = FilenameSanitizer.uniqueName("untitled folder", existing: Set(items.map(\.name)))
        Task { [weak self] in
            guard let self else { return }
            do {
                let folder = try await self.files.createFolder(in: parent, name: name)
                self.registerNewFolderUndo(folder.path)
                self.forgetListings([parent])
                guard self.currentPath == parent, !self.isSearchActive else { return }
                self.insert(folder)
                self.selection = [folder.id]
                self.beginRename()
            } catch {
                self.app?.report(error.asDSMError, context: "creating a folder")
            }
        }
    }

    /// Puts a folder just made where the current order has it.
    private func insert(_ made: RemoteFile) {
        var folder = made
        folder.modified = folder.modified ?? .now
        guard !items.contains(where: { $0.id == folder.id }) else { return }
        let isGrouped = app?.settings.foldersFirst ?? true
        let group = (isGrouped ? items.filter(\.isDirectory) : items) + [folder]
        let ordered = group.sorted(by: sort)
        let place = ordered.firstIndex { $0.id == folder.id } ?? 0
        let index = place == 0 ? 0 : (items.firstIndex { $0.id == ordered[place - 1].id } ?? -1) + 1
        items.insert(folder, at: index)
        if paging.foldersFirst {
            paging.directoriesTotal = (paging.directoriesTotal ?? 0) + 1
            paging.directoriesLoaded += 1
        } else {
            paging.combinedTotal = (paging.combinedTotal ?? 0) + 1
            paging.combinedLoaded += 1
        }
    }

    func beginRename() {
        guard canRename, let item = selectedItems.first else { return }
        renameText = item.name
        renamingID = item.id
    }

    func cancelRename() {
        renamingID = nil
    }

    func commitRename() {
        guard let id = renamingID, let item = listedItems.first(where: { $0.id == id }) else { renamingID = nil; return }
        let newName = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingID = nil
        guard !newName.isEmpty, newName != item.name else { return }
        guard !newName.contains("/") else { app?.report(.invalidName, context: "renaming"); return }
        let siblings = item.parentPath == currentPath ? items : (childItems[item.parentPath] ?? [])
        if siblings.contains(where: { $0.name == newName && $0.id != id }) {
            app?.report(.fileConflict(name: newName), context: "renaming")
            return
        }
        rename(item.path, to: newName)
    }

    /// The new name shows at once; the old one comes back if the NAS refuses.
    func rename(_ path: String, to newName: String, registersUndo: Bool = true) {
        let parent = RemotePath.parent(of: path)
        let target = RemotePath.join(parent, newName)
        showRenamed(path, as: target)
        Task { [weak self] in
            guard let self else { return }
            do {
                let renamed = try await self.files.rename(path: path, to: newName)
                if renamed.path != target { self.showRenamed(target, as: renamed.path) }
                if registersUndo { self.registerRenameUndo(path: renamed.path, oldName: RemotePath.lastComponent(path)) }
                await self.connection.thumbnails.invalidate(path: path)
                // Read again for its new place in the order.
                self.forgetListings([path])
                self.refreshIfShowing([parent])
            } catch {
                self.showRenamed(target, as: path)
                self.app?.report(error.asDSMError, context: "renaming")
            }
        }
    }

    private func showRenamed(_ path: String, as newPath: String) {
        func update(_ file: inout RemoteFile) {
            file.path = newPath
            file.name = RemotePath.lastComponent(newPath)
        }
        let parent = RemotePath.parent(of: path)
        let wasSelected = selection.contains(path)
        if let index = items.firstIndex(where: { $0.id == path }) {
            update(&items[index])
        } else if let index = childItems[parent]?.firstIndex(where: { $0.id == path }) {
            update(&childItems[parent]![index])
        }
        if expandedPaths.contains(path) {
            expandedPaths.remove(path)
            childItems[path] = nil
            expandedPaths.insert(newPath)
        }
        if let favorite = favorites.firstIndex(of: path) { favorites[favorite] = newPath }
        if wasSelected { selection = selection.subtracting([path]).union([newPath]) }
    }

    // MARK: Leaving the list

    private func hide(_ paths: [String]) {
        leaving.formUnion(paths)
        func isLeaving(_ file: RemoteFile) -> Bool { leaving.contains(file.path) }
        if items.contains(where: isLeaving) { items.removeAll(where: isLeaving) }
        for (folder, children) in childItems where children.contains(where: isLeaving) { childItems[folder] = children.filter { !isLeaving($0) } }
        if let results = searchResults, results.contains(where: isLeaving) { searchResults = results.filter { !isLeaving($0) } }
        selection.subtract(paths)
    }

    /// Puts items back that weren't moved or deleted after all.
    private func restore(_ paths: [String]) {
        guard !leaving.isDisjoint(with: paths) else { return }
        leaving.subtract(paths)
        refreshIfShowing(Set(paths.map(RemotePath.parent(of:))))
        if isSearchActive { updateSearch() }
    }

    /// Items of the folder being shown that have left the list but may still be counted by the NAS.
    var leavingCount: Int { leaving.count { RemotePath.parent(of: $0) == currentPath } }

    /// Picks up changes made elsewhere, without a spinner or a message.
    func refreshQuietly(after seconds: TimeInterval) {
        guard isLinkUsable, hasLoadedOnce, !isLoading, !isLoadingMore, !isSearchActive, renamingID == nil,
              (paging.total ?? 0) <= Self.pageSize, !operations.contains(where: { $0.state == .running }),
              Date.now.timeIntervalSince(lastLoaded) > seconds else { return }
        lastLoaded = .now
        reload(preserveSelection: true, quietly: true)
    }

    // MARK: Delete

    func requestDelete() {
        guard canModifySelection else { return }
        let targets = selectedItems
        deleteRequest = DeleteRequest(paths: targets.map(\.path), names: targets.map(\.name), nasName: connection.profile.displayName)
    }

    func confirmDelete(_ request: DeleteRequest) {
        deleteRequest = nil
        hide(request.paths)
        Task { [weak self] in
            guard let self else { return }
            do {
                let taskID = try await self.files.startDelete(paths: request.paths)
                let files = self.files
                self.track(kind: .delete, paths: request.paths, destination: nil,
                           status: { try await files.deleteStatus(taskID: taskID) },
                           stop: { await files.stopDelete(taskID: taskID) })
            } catch {
                self.restore(request.paths)
                self.app?.report(error.asDSMError, context: "deleting")
            }
        }
    }

    // MARK: Copy, move, paste

    func copySelection(cut: Bool) {
        guard cut ? canModifySelection : !selection.isEmpty else { return }
        clipboard = FileClipboard(paths: selectedItems.map(\.path), isCut: cut)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(selectedItems.map(\.name).joined(separator: "\n"), forType: .string)
    }

    func paste() {
        guard canPaste, let clipboard else { return }
        place(clipboard.paths, in: currentPath, move: clipboard.isCut)
        if clipboard.isCut { self.clipboard = nil }
    }

    /// Finder's "Move Item Here": pastes copied items by moving them.
    func pasteMoving() {
        guard canPaste, let clipboard else { return }
        place(clipboard.paths, in: currentPath, move: true)
        self.clipboard = nil
    }

    /// Copies or moves items into a folder. Copying an item into the folder it's
    /// already in makes a duplicate, as in Finder.
    private func place(_ paths: [String], in folder: String, move: Bool) {
        let here = paths.filter { RemotePath.parent(of: $0) == folder }
        let elsewhere = paths.filter { RemotePath.parent(of: $0) != folder }
        if !move, !here.isEmpty { duplicate(paths: here) }
        if !elsewhere.isEmpty { startCopyMove(paths: elsewhere, destination: folder, move: move, overwrite: nil) }
    }

    /// Whether Finder files can be uploaded into `folder` (not the list of shares itself).
    func canUploadInto(_ folder: String) -> Bool {
        availability == .available && isLinkUsable && folder != RemotePath.root
    }

    /// Items dragged onto a folder: moved there, or copied with Option. Dropping
    /// an item where it already is, or a folder into itself, does nothing.
    func dropItems(paths: [String], into folder: String, copy: Bool) {
        guard isLinkUsable, folder != RemotePath.root else { return }
        let movable = paths.filter { path in
            guard path != folder, !RemotePath.isWithin(folder, ancestor: path) else { return false }
            return copy || RemotePath.parent(of: path) != folder
        }
        guard !movable.isEmpty else { return }
        if !copy, movable.contains(where: { path in shareRoots.contains(path) }) {
            app?.post(Banner(style: .warning, title: "Shared folders can’t be moved"))
            return
        }
        place(movable, in: folder, move: !copy)
    }

    private var shareRoots: Set<String> { Set(sharePaths) }

    func requestCopyMove(move: Bool) {
        guard move ? canModifySelection : !selection.isEmpty else { return }
        copyMoveRequest = CopyMoveRequest(paths: selectedItems.map(\.path), move: move)
    }

    func performCopyMove(_ request: CopyMoveRequest, destination: String) {
        copyMoveRequest = nil
        if request.move, request.paths.contains(where: { RemotePath.isWithin(destination, ancestor: $0) }) {
            app?.post(Banner(style: .warning, title: "A folder can’t be moved into itself"))
            return
        }
        startCopyMove(paths: request.paths, destination: destination, move: request.move, overwrite: nil)
    }

    /// Starts a server-side copy/move. `overwrite == nil` makes DSM report
    /// conflicts; the user then chooses, and the operation is started again
    /// deliberately — never retried blindly.
    func startCopyMove(paths: [String], destination: String, move: Bool, overwrite: Bool?, registersUndo: Bool = true) {
        if move { hide(paths) }
        Task { [weak self] in
            guard let self else { return }
            do {
                let taskID = try await self.files.startCopyMove(paths: paths, destination: destination, move: move, overwrite: overwrite)
                let files = self.files
                self.track(kind: move ? .move : .copy, paths: paths, destination: destination,
                           status: { try await files.copyMoveStatus(taskID: taskID) },
                           stop: { await files.stopCopyMove(taskID: taskID) },
                           onSuccess: { [weak self] in
                               // Replacing an item can't be put back, so it isn't undoable.
                               if move, registersUndo, overwrite == nil { self?.registerMoveUndo([FileMove(paths: paths, destination: destination)]) }
                           },
                           onConflict: { [weak self] names in
                               self?.restore(paths)
                               self?.askConflict(.copyMove(move: move), names: names) { resolution in
                                   guard let resolution else { return }
                                   self?.startCopyMove(paths: paths, destination: destination, move: move, overwrite: resolution == .replace, registersUndo: registersUndo)
                               }
                           })
            } catch {
                self.restore(paths)
                self.app?.report(error.asDSMError, context: move ? "moving" : "copying")
            }
        }
    }

    // MARK: Background operations

    func track(kind: FileOperation.Kind, paths: [String], destination: String?,
                       status: @escaping @Sendable () async throws -> BackgroundTaskStatus,
                       stop: @escaping @Sendable () async -> Void,
                       onSuccess: (() -> Void)? = nil,
                       onConflict: (([String]) -> Void)? = nil) {
        let operation = FileOperation(id: UUID(), kind: kind, itemCount: paths.count, sourcePaths: paths, destinationPath: destination,
                                      progress: 0, processedBytes: nil, totalBytes: nil, state: .running, startedAt: .now)
        operations.append(operation)
        let id = operation.id
        stopHandlers[id] = stop
        successHandlers[id] = onSuccess
        operationTasks[id] = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                do {
                    let current = try await status()
                    guard let self else { return }
                    self.update(id) { op in
                        op.progress = current.progress
                        op.processedBytes = current.processedBytes
                        op.totalBytes = current.totalBytes
                    }
                    if current.finished {
                        self.complete(id, state: current.failedPaths.isEmpty ? .finished : .partial(failedPaths: current.failedPaths))
                        return
                    }
                } catch {
                    let mapped = error.asDSMError
                    guard let self else { return }
                    if case .fileConflict = mapped, let onConflict {
                        self.remove(id)
                        let names = paths.map(RemotePath.lastComponent)
                        onConflict(names)
                        return
                    }
                    if mapped.isCancellation { return }
                    self.complete(id, state: .failed(mapped.presentation))
                    if mapped.isConnectivityFailure { self.app?.report(mapped, context: "tracking a file operation") }
                    return
                }
                try? await Task.sleep(for: RetryPolicy.taskPolling.delay(forAttempt: attempt))
                attempt += 1
                if attempt > 1_200 {
                    self?.complete(id, state: .failed(ErrorPresentation(title: "Still running on the NAS",
                                                                       message: "NAS Guy stopped watching this operation. It may still finish on the NAS.",
                                                                       recovery: "Refresh later to see the result.")))
                    return
                }
            }
        }
    }

    /// Stops a running server-side operation. Whatever DSM completed before
    /// the stop is kept, and the affected folders are refreshed.
    func stopOperation(_ id: UUID) {
        guard let operation = operations.first(where: { $0.id == id }), operation.state == .running else { return }
        operationTasks[id]?.cancel()
        operationTasks[id] = nil
        let stop = stopHandlers.removeValue(forKey: id)
        Task { [weak self] in
            await stop?()
            self?.complete(id, state: .cancelled)
        }
    }

    @ObservationIgnored private var stopHandlers: [UUID: @Sendable () async -> Void] = [:]

    /// Shows `work` as one operation, with progress and Stop, for work that
    /// takes several steps on the NAS.
    func perform(_ kind: FileOperation.Kind, paths: [String], destination: String?,
                 _ work: @escaping (UUID) async throws -> Void) {
        let operation = FileOperation(id: UUID(), kind: kind, itemCount: paths.count, sourcePaths: paths, destinationPath: destination,
                                      progress: nil, processedBytes: nil, totalBytes: nil, state: .running, startedAt: .now)
        operations.append(operation)
        let id = operation.id
        operationTasks[id] = Task { [weak self] in
            do {
                try await work(id)
                self?.complete(id, state: .finished)
            } catch {
                let mapped = error.asDSMError
                // Stop already marked it as stopped.
                guard let self, !mapped.isCancellation, !Task.isCancelled else { return }
                self.complete(id, state: .failed(mapped.presentation))
                self.app?.report(mapped, context: kind.verb.lowercased())
            }
        }
    }

    /// Waits for one background task on the NAS to finish, as a step of `id`.
    func waitForTask(_ id: UUID, status: @escaping @Sendable () async throws -> BackgroundTaskStatus,
                     stop: @escaping @Sendable () async -> Void) async throws {
        stopHandlers[id] = stop
        defer { stopHandlers[id] = nil }
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let current = try await status()
            update(id) { $0.progress = current.progress }
            if current.finished {
                if !current.failedPaths.isEmpty { throw DSMError.partialCompletion(succeeded: 0, failed: current.failedPaths.count) }
                return
            }
            try await Task.sleep(for: RetryPolicy.taskPolling.delay(forAttempt: attempt))
            attempt += 1
        }
    }

    func showProgress(_ fraction: Double, of id: UUID) { update(id) { if $0.state == .running { $0.progress = fraction } } }

    private func update(_ id: UUID, _ change: (inout FileOperation) -> Void) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        change(&operations[index])
    }

    private func complete(_ id: UUID, state: FileOperation.State) {
        operationTasks[id] = nil
        stopHandlers[id] = nil
        let onSuccess = successHandlers.removeValue(forKey: id)
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        operations[index].state = state
        if state == .finished { operations[index].progress = 1; onSuccess?() }
        let operation = operations[index]
        if state == .finished {
            let here = Set(operation.sourcePaths.filter { leaving.contains($0) && RemotePath.parent(of: $0) == currentPath })
            settling.formUnion(here)
            leaving.subtract(Set(operation.sourcePaths).subtracting(here))
        } else {
            leaving.subtract(operation.sourcePaths)
        }
        refreshIfShowing(operation.affectedDirectories)
        if case .partial(let failed) = state {
            app?.post(Banner(style: .warning, title: operation.summary,
                             message: "Couldn’t \(operation.kind == .delete ? "delete" : "process"): " + failed.map(RemotePath.lastComponent).prefix(3).joined(separator: ", ")))
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(state == .finished ? 3 : 8))
            self?.remove(id)
        }
    }

    private func remove(_ id: UUID) {
        operations.removeAll { $0.id == id }
    }

    // MARK: Conflicts

    private func askConflict(_ context: ConflictPrompt.Context, names: [String], action: @escaping (ConflictResolution?) -> Void) {
        pendingConflictAction = action
        conflictPrompt = ConflictPrompt(context: context, names: names)
    }

    func resolveConflict(_ resolution: ConflictResolution?) {
        let action = pendingConflictAction
        pendingConflictAction = nil
        conflictPrompt = nil
        action?(resolution)
    }

    // MARK: Upload

    /// Uploads local files and folders into `folder` (default: the current folder).
    func upload(_ urls: [URL], into folder: String? = nil) {
        let destination = folder ?? currentPath
        guard availability == .available, destination != RemotePath.root, isLinkUsable else { return }
        for url in urls where url.startAccessingSecurityScopedResource() { scopedURLs.append(url) }
        Task { [weak self] in
            guard let self else { return }
            let plan = await UploadPlanner.plan(urls)
            let topNames = Array(Set(plan.topLevelNames))
            var existing: Set<String> = []
            do {
                let found = try await self.files.info(paths: topNames.map { RemotePath.join(destination, $0) })
                existing = Set(found.map(\.name))
            } catch {
                let mapped = error.asDSMError
                if mapped != .fileNotFound {
                    self.app?.report(mapped, context: "checking the upload destination")
                    return
                }
            }
            if existing.isEmpty {
                self.startUpload(plan, destination: destination, resolution: nil, existing: [])
            } else {
                self.askConflict(.upload, names: existing.sorted()) { [weak self] resolution in
                    guard let resolution else { return }
                    self?.startUpload(plan, destination: destination, resolution: resolution, existing: existing)
                }
            }
        }
    }

    private func startUpload(_ plan: UploadPlan, destination: String, resolution: ConflictResolution?, existing: Set<String>) {
        guard let app else { return }
        let batchID = UUID()
        let profileID = connection.profile.id
        let preserve = app.settings.preserveModificationDates
        let files = self.files
        // Map conflicting top-level names for "Keep Both".
        var renamed: [String: String] = [:]
        var taken = existing.union(items.map(\.name))
        if resolution == .keepBoth {
            for name in existing {
                let unique = FilenameSanitizer.uniqueName(name, existing: taken)
                taken.insert(unique)
                renamed[name] = unique
            }
        }
        let skipped = resolution == .skip ? existing : []
        func remote(_ relative: [String]) -> [String] {
            guard let first = relative.first else { return relative }
            return [renamed[first] ?? first] + relative.dropFirst()
        }

        let emptyDirectories = plan.directories.filter { !skipped.contains($0.first ?? "") }.map { remote($0) }
        if !emptyDirectories.isEmpty {
            Task {
                for components in emptyDirectories {
                    try? await files.ensureFolder(components.reduce(destination) { RemotePath.join($0, $1) })
                }
            }
        }
        var batch: [TransferJob] = []
        for item in plan.files where !skipped.contains(item.relativeComponents.first ?? "") {
            let components = remote(item.relativeComponents)
            let folder = components.dropLast().reduce(destination) { RemotePath.join($0, $1) }
            let name = components.last ?? item.url.lastPathComponent
            var record = TransferRecord(batchID: batchID, profileID: profileID, direction: .upload,
                                        source: (item.url.path as NSString).abbreviatingWithTildeInPath,
                                        destination: folder, filename: name, totalBytes: item.size)
            record.isRecoverable = true
            let conflict: ConflictResolution? = resolution == .replace && existing.contains(item.relativeComponents.first ?? "") ? .replace : nil
            batch.append(TransferJob(record: record, work: TransferJobs.upload(files: files, localURL: item.url, remoteFolder: folder, remoteName: name,
                                                                               conflict: conflict, preserveModificationDate: preserve)))
        }
        for unreadable in plan.unreadable {
            let record = TransferRecord(batchID: batchID, profileID: profileID, direction: .upload,
                                        source: (unreadable.path as NSString).abbreviatingWithTildeInPath,
                                        destination: destination, filename: unreadable.lastPathComponent, totalBytes: nil)
            batch.append(TransferJob(record: record) { _ in throw DSMError.localFileUnreadable(name: unreadable.lastPathComponent) })
        }
        app.transfers.enqueue(batch)
        if batch.isEmpty, !emptyDirectories.isEmpty {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                self?.refreshIfShowing([destination])
            }
        }
    }

    /// Called by the transfer store when an upload batch finishes.
    func uploadsFinished(in folder: String, failures: Int, total: Int) {
        let affected: Set<String> = [folder, RemotePath.parent(of: folder)]
        refreshIfShowing(affected.union([currentPath].filter { RemotePath.isWithin(folder, ancestor: $0) }))
        if failures > 0 {
            app?.post(Banner(style: .warning, title: "\(total - failures) of \(total) uploads finished",
                             message: "\(failures) item\(failures == 1 ? "" : "s") couldn’t be uploaded. Open Transfers for details.",
                             action: .showTransfers))
        }
    }

    // MARK: Download

    /// Downloads the selection to a local folder chosen by the user (or the
    /// default folder from Settings).
    func downloadSelection() {
        let targets = selectedItems
        guard !targets.isEmpty, let app else { return }
        Task { [weak self] in
            guard let self else { return }
            guard let folder = await self.downloadDestination() else { return }
            let conflicts = targets.map { FilenameSanitizer.sanitize($0.name) }
                .filter { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
            if conflicts.isEmpty {
                self.startDownload(targets, into: folder, resolution: .keepBoth)
            } else {
                self.askConflict(.download, names: conflicts) { [weak self] resolution in
                    guard let resolution else { return }
                    self?.startDownload(targets, into: folder, resolution: resolution)
                }
            }
            _ = app
        }
    }

    private func downloadDestination() async -> URL? {
        guard let app else { return nil }
        if let path = app.settings.defaultDownloadFolderPath {
            if let url = app.environment.bookmarks.resolveAndAccess(path: path) {
                scopedURLs.append(url)
                return url
            }
            app.post(Banner(style: .warning, title: "The default download folder isn’t available",
                            message: "Choose a folder for this download. You can change the default in Settings."))
        }
        guard let url = await FilePanelBridge.chooseFolder(title: "Choose a Download Folder", prompt: "Download Here") else { return nil }
        app.environment.bookmarks.remember(url)
        app.connections.rememberDestination(url.path)
        return url
    }

    private func startDownload(_ targets: [RemoteFile], into folder: URL, resolution: ConflictResolution) {
        guard let app else { return }
        let batchID = UUID()
        let profileID = connection.profile.id
        let files = self.files
        var names = LocalNames()
        for item in targets {
            if item.isDirectory {
                Task { [weak self] in
                    do {
                        let entries = try await files.enumerate(folder: item.path)
                        let layout = try await Self.prepareFolder(for: item, entries: entries, in: folder, keepingBoth: resolution == .keepBoth)
                        app.transfers.enqueue(layout.map { entry in
                            let record = TransferRecord(batchID: batchID, profileID: profileID, direction: .download, source: entry.remote.path,
                                                        destination: (entry.local.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                                                        filename: entry.local.lastPathComponent, totalBytes: entry.remote.size)
                            return TransferJob(record: record, work: TransferJobs.download(files: files, remotePath: entry.remote.path, localURL: entry.local, conflict: .replace))
                        })
                    } catch {
                        self?.app?.report(error.asDSMError, context: "downloading a folder")
                    }
                }
            } else {
                do {
                    // Two of the items can have the same name (search results from different folders): the
                    // second is numbered, never put over the first.
                    let wanted = FilenameSanitizer.sanitize(item.name)
                    let name = names.next(wanted)
                    let local = try FilenameSanitizer.destination(for: name, in: folder)
                    let conflict = name == wanted ? resolution : .keepBoth
                    let record = TransferRecord(batchID: batchID, profileID: profileID, direction: .download, source: item.path,
                                                destination: (folder.path as NSString).abbreviatingWithTildeInPath,
                                                filename: local.lastPathComponent, totalBytes: item.size)
                    app.transfers.enqueue(record, work: TransferJobs.download(files: files, remotePath: item.path, localURL: local, conflict: conflict))
                } catch {
                    app.report(error.asDSMError, context: "downloading")
                }
            }
        }
    }

    /// Makes the folders of a folder download, away from the main actor, and returns the files to fetch into them.
    @concurrent nonisolated static func prepareFolder(for item: RemoteFile, entries: [RemoteFile], in folder: URL, keepingBoth: Bool) async throws -> [FolderLayout.Item] {
        var root = try FilenameSanitizer.destination(components: [item.name], in: folder, isDirectory: true)
        if keepingBoth, FileManager.default.fileExists(atPath: root.path) { root = FilenameSanitizer.uniqueURL(root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let layout = FolderLayout(entries: entries, remoteRoot: item.path, root: root)
        if layout.skipped > 0 {
            DiagnosticJournal.note("transfers", .warning, "Skipped \(layout.skipped) unsafe remote path(s) during folder download")
        }
        for entry in layout.items where entry.remote.isDirectory {
            try FileManager.default.createDirectory(at: entry.local, withIntermediateDirectories: true)
        }
        return layout.items.filter { !$0.remote.isDirectory }
    }

    // MARK: Share links

    func requestShareLinks() {
        guard canShare else { return }
        let targets = selectedItems
        Task { [weak self] in
            guard let self, let options = await self.files.shareLinkOptions() else { return }
            self.shareRequest = ShareRequest(paths: targets.map(\.path), names: targets.map(\.name), options: options)
        }
    }

    func createShareLinks(password: String?, expires: Date?) {
        guard var request = shareRequest else { return }
        request.isWorking = true
        request.error = nil
        shareRequest = request
        let paths = request.options.supportsMultipleItems ? request.paths : Array(request.paths.prefix(1))
        Task { [weak self] in
            guard let self else { return }
            do {
                let links = try await self.files.createShareLinks(paths: paths, password: request.options.supportsPassword ? password : nil,
                                                                  expires: request.options.supportsExpiry ? expires : nil)
                self.shareRequest?.links = links
                self.shareRequest?.isWorking = false
                Log.files.info("Created \(links.count, privacy: .public) share link(s)")
            } catch {
                let mapped = error.asDSMError
                self.shareRequest?.isWorking = false
                self.shareRequest?.error = mapped.presentation
            }
        }
    }

    // MARK: Quick Look

    /// Space: opens Quick Look on the selection, or closes it.
    func toggleQuickLook() {
        if quickLookItem != nil { closeQuickLook() } else { previewSelection() }
    }

    func previewSelection() {
        guard let item = selectedItems.first else { return }
        preview(item)
    }

    /// Opens Quick Look on an item. A file it can show is fetched first; for
    /// anything else it shows the icon, as Finder does.
    func preview(_ item: RemoteFile, delay: Duration = .zero) {
        previewTask?.cancel()
        discardPreview()
        quickLookItem = item
        previewingPath = item.path
        let files = self.files
        previewTask = Task { [weak self] in
            // Items only passed over with the arrow keys aren't fetched.
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            var folder: URL?
            var isShown = false
            // A preview that was passed over or failed leaves nothing behind.
            defer { if !isShown, let folder { try? FileManager.default.removeItem(at: folder) } }
            do {
                let made = try LocalCopies.folder("Previews", id: UUID().uuidString)
                folder = made
                let url: URL
                if item.isPreviewable {
                    url = try FilenameSanitizer.destination(for: item.name, in: made)
                    _ = try await files.download(path: item.path, into: url, progress: { _, _ in })
                } else {
                    url = made.appending(path: "icon.png")
                    try SystemFileIcon.png(for: item)?.write(to: url)
                }
                guard let self, !Task.isCancelled else { return }
                isShown = true
                self.previewingPath = nil
                self.quickLookURL = url
            } catch {
                let mapped = error.asDSMError
                guard let self, !Task.isCancelled, !mapped.isCancellation else { return }
                self.closeQuickLook()
                self.app?.report(mapped, context: "previewing")
            }
        }
    }

    func closeQuickLook() {
        previewTask?.cancel()
        discardPreview()
        previewingPath = nil
        if quickLookItem != nil { quickLookItem = nil }
    }

    private func discardPreview() {
        guard let url = quickLookURL else { return }
        quickLookURL = nil
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    /// While Quick Look is open, it shows whatever is selected.
    private func followSelectionInQuickLook() {
        guard let shown = quickLookItem, selection.count == 1, let item = selectedItems.first, item.id != shown.id else { return }
        preview(item, delay: .milliseconds(120))
    }

    // MARK: Search

    private func updateSearch() {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            searchCoordinator.cancel()
            searchResults = nil
            isSearching = false
            searchError = nil
            return
        }
        selection.removeAll()
        isSearching = true
        searchFinished = false
        searchError = nil
        let folders: [String]
        if searchScope == .allShares || isAtRoot {
            folders = sharePaths.isEmpty ? (isAtRoot ? items.map(\.path) : [currentPath]) : sharePaths
        } else {
            folders = [currentPath]
        }
        searchCoordinator.search(query: query, folders: folders, files: files, apply: { [weak self] update in
            guard let self else { return }
            self.searchResults = update.results
            self.searchTotal = update.total
            self.searchFinished = update.finished
            self.searchHasMore = update.results.count < update.total
            if update.finished { self.isSearching = false }
        }, failed: { [weak self] error in
            self?.isSearching = false
            self?.searchError = error.presentation
            self?.app?.report(error, context: "searching")
        })
    }

    func loadMoreSearchResults() {
        Task { [weak self] in
            guard let self else { return }
            try? await self.searchCoordinator.loadMore { [weak self] update in
                self?.searchResults = update.results
                self?.searchTotal = update.total
                self?.searchHasMore = update.results.count < update.total
            }
        }
    }

    var searchScopeDescription: String {
        if searchScope == .allShares || isAtRoot { return "Searching all shared folders" }
        return "Searching “\(currentName)” and its subfolders"
    }

    /// Loads (or returns cached) thumbnail data for an image file.
    func thumbnail(for item: RemoteFile, size: String = "small") async -> Data? {
        guard item.hasThumbnail, isLinkUsable else { return nil }
        return await connection.thumbnails.thumbnail(for: item.path, size: size)
    }
}

/// What an upload consists of, computed off the main actor.
struct UploadPlan: Sendable {
    struct Item: Sendable {
        var url: URL
        var relativeComponents: [String]
        var size: Int64?
    }

    var files: [Item] = []
    /// Directories (relative components) that must exist, including empty ones.
    var directories: [[String]] = []
    var unreadable: [URL] = []
    var topLevelNames: [String] = []
}

enum UploadPlanner {
    /// Walks dropped or chosen URLs; folders are expanded recursively.
    nonisolated static func plan(_ urls: [URL]) async -> UploadPlan {
        var plan = UploadPlan()
        let fileManager = FileManager.default
        for url in urls {
            let name = url.lastPathComponent
            plan.topLevelNames.append(name)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                plan.unreadable.append(url)
                continue
            }
            if isDirectory.boolValue {
                plan.directories.append([name])
                let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .isReadableKey, .isSymbolicLinkKey]
                guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants]) else {
                    plan.unreadable.append(url)
                    continue
                }
                let base = url.standardizedFileURL.pathComponents.count
                while let child = enumerator.nextObject() as? URL {
                    let values = try? child.resourceValues(forKeys: Set(keys))
                    if values?.isSymbolicLink == true { continue }
                    let components = [name] + Array(child.standardizedFileURL.pathComponents.dropFirst(base))
                    if values?.isDirectory == true {
                        plan.directories.append(components)
                    } else if values?.isReadable == false {
                        plan.unreadable.append(child)
                    } else {
                        plan.files.append(.init(url: child, relativeComponents: components, size: values?.fileSize.map(Int64.init)))
                    }
                }
            } else if fileManager.isReadableFile(atPath: url.path) {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                plan.files.append(.init(url: url, relativeComponents: [name], size: size))
            } else {
                plan.unreadable.append(url)
            }
        }
        // Only directories with no files beneath them need explicit creation.
        var occupied: Set<[String]> = []
        for file in plan.files {
            var folder = Array(file.relativeComponents.dropLast())
            // Its parents were added along with the first file in it.
            while !folder.isEmpty, occupied.insert(folder).inserted { folder.removeLast() }
        }
        plan.directories.removeAll { occupied.contains($0) }
        return plan
    }
}
