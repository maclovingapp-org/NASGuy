import SwiftUI
import UniformTypeIdentifiers

/// The Files section, laid out like a Finder window: the toolbar, tabs, the
/// list or icons, the path and status bars, and the info panel.
struct FilesView: View {
    @Bindable var store: FileBrowserStore
    @Environment(AppStore.self) private var app
    @FocusState private var searchFocused: Bool
    @Environment(\.undoManager) private var undoManager
    @AppStorage("files.showsPathBar") private var showsPathBar = true
    @AppStorage("files.viewMode") private var viewMode: FilesViewMode = .list

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if store.showsTabs {
                FileTabBar(store: store)
                    .padding(.horizontal, Metrics.contentInset)
                    .padding(.bottom, 10)
            }
            VStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if store.availability.isAvailable {
                    if showsPathBar {
                        Divider()
                        PathBar(store: store)
                    }
                    FilesStatusBar(store: store, viewMode: viewMode)
                }
            }
            .detailsPanel(isShown: store.showsInfo) { FileInspectorView(store: store) }
        }
        .focusedSceneValue(\.sectionActions, actions)
        .instrumentSheet(isPresented: $store.isGoingToFolder) { GoToFolderSheet(store: store).nasGuySheet() }
        .instrumentSheet(item: $store.shareRequest) { _ in
            ShareLinkSheet(store: store)
                .nasGuySheet()
        }
        .instrumentSheet(item: $store.copyMoveRequest) { request in
            RemoteFolderPicker(files: store.connection.files,
                               title: request.move ? "Move \(itemsText(request.paths.count)) To…" : "Copy \(itemsText(request.paths.count)) To…",
                               actionTitle: request.move ? "Move Here" : "Copy Here",
                               startPath: store.isAtRoot ? RemotePath.root : store.currentPath,
                               excluded: request.move ? Set(request.paths) : []) { destination in
                store.performCopyMove(request, destination: destination)
            } onCancel: {
                store.copyMoveRequest = nil
            }
        }
        .instrumentAlert(deleteAlert)
        .instrumentAlert(conflictAlert)
        .onAppear { store.start() }
        .onDisappear { store.closeQuickLook() }
        .onChange(of: app.isWindowKey) { _, isKey in if isKey { store.refreshQuietly(after: 2) } }
        .task {
            // Changes made elsewhere show up while the window is in use. It stops
            // when nobody is there, so the NAS can put its disks to sleep.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: ~0)!)
                if app.isWindowKey, idle < 60 { store.refreshQuietly(after: 12) }
            }
        }
        .onChange(of: undoManager, initial: true) { store.undoManager = undoManager }
        // A container, so this ID doesn't replace those of the controls inside.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("files-view")
    }

    // MARK: Content states

    /// The list or icons stay in place from folder to folder; what there is to
    /// say about an empty or failed one is laid over them.
    @ViewBuilder
    private var content: some View {
        if !store.availability.isAvailable {
            InstrumentEmptyState {
                Label("Files aren’t available", icon: "folder.badge.questionmark")
            } description: {
                Text(store.availability.summary + ". File Station access is needed to browse this NAS.")
            }
        } else {
            VStack(spacing: 0) {
                if store.isSearchActive { searchHeader }
                fileList(items: store.displayedItems, isSearchResult: store.isSearchActive)
                    .overlay { if store.isSearchActive { searchNotice } else { folderNotice } }
            }
        }
    }

    /// The folder's items as a list or as icons, per the toolbar's view switch.
    @ViewBuilder
    private func fileList(items: [RemoteFile], isSearchResult: Bool) -> some View {
        switch viewMode {
        case .list: FileListView(store: store, items: items, isSearchResult: isSearchResult)
        case .grid: FileIconView(store: store, items: items, isSearchResult: isSearchResult)
        }
    }

    @ViewBuilder
    private var folderNotice: some View {
        if store.isLoading && !store.hasLoadedOnce {
            // Only appears if loading takes a noticeable moment.
            LoadingState(text: "Loading \(store.currentName)…", delay: .milliseconds(500)).allowsHitTesting(false)
        } else if let error = store.loadError, store.items.isEmpty {
            InstrumentEmptyState {
                Label(error.title, icon: "exclamationmark.triangle")
            } description: {
                Text([error.message, error.recovery].compactMap { $0 }.joined(separator: " "))
            } actions: {
                Button("Try Again") { store.refresh() }
                if !store.isAtRoot { Button("Go to Shared Folders") { store.navigate(to: RemotePath.root) } }
            }
            .background(Instrument.card)
        } else if store.items.isEmpty && store.hasLoadedOnce {
            // Clicks and drops go through to the folder underneath.
            if store.isAtRoot {
                InstrumentEmptyState("No shared folders", systemImage: "externaldrive.badge.questionmark",
                                     description: Text("This account can’t see any shared folders. An administrator can grant access in DSM."))
                    .allowsHitTesting(false)
            } else {
                Text("This folder is empty")
                    .foregroundStyle(.inkTertiary)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("empty-folder")
            }
        }
    }

    private var searchHeader: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                LineIcon("magnifyingglass").foregroundStyle(.inkSecondary)
                Text(store.searchScopeDescription)
                Spacer()
                if store.isSearching {
                    ProgressView().controlSize(.small)
                    Text("Searching the NAS…")
                } else if !store.displayedItems.isEmpty {
                    Text("\(store.searchTotal) result\(store.searchTotal == 1 ? "" : "s")").monospacedDigit()
                }
            }
            .font(.ui(.body))
            .foregroundStyle(.inkSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            InstrumentRowDivider()
        }
    }

    @ViewBuilder
    private var searchNotice: some View {
        if store.displayedItems.isEmpty {
            Group {
                if store.isSearching {
                    LoadingState(text: "Searching for “\(store.searchText)”…")
                } else if let error = store.searchError {
                    InstrumentEmptyState(error.title, systemImage: "exclamationmark.triangle", description: Text(error.message))
                } else {
                    InstrumentEmptyState.search(text: store.searchText)
                        .accessibilityIdentifier("no-search-results")
                }
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        TopBar {
            BarGroup {
                BarIconButton(title: "Back (⌘[)", symbol: "chevron.backward") { store.goBack() }
                    .disabled(!store.canGoBack)
                BarIconButton(title: "Forward (⌘])", symbol: "chevron.forward") { store.goForward() }
                    .disabled(!store.canGoForward)
            }
            BarTitle(title: store.isSearchActive ? "Searching “\(store.currentName)”" : store.currentName,
                     subtitle: store.isSearchActive ? "" : store.itemCountText)
                .layoutPriority(-1)
            Spacer(minLength: 8)
            BarGroup {
                ForEach(FilesViewMode.allCases, id: \.self) { mode in
                    BarIconButton(title: mode == .list ? "Show as List (⌥⌘1)" : "Show as Icons (⌥⌘2)",
                                  symbol: mode == .list ? "list.bullet" : "square.grid.2x2", isOn: viewMode == mode) { viewMode = mode }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("View")
            .accessibilityIdentifier("toolbar-view-mode")
            BarGroup {
                BarMenu(title: "New", symbol: "plus", help: "New folder or upload (⇧⌘N, ⇧⌘U)") {
                    [.button("New Folder", symbol: "folder.badge.plus", disabled: !store.canCreateFolder) { store.newFolder() },
                     .button("Upload Files…", symbol: "square.and.arrow.up", disabled: !store.canUpload) { chooseUpload() }]
                }
                .accessibilityIdentifier("toolbar-new")
                BarIconButton(title: "Download (⌥⌘D)", symbol: "arrow.down.to.line") { store.downloadSelection() }
                    .disabled(!store.canDownload)
                Menu {
                    FileContextMenu(store: store, ids: store.selection, isSearchResult: store.isSearchActive)
                } label: {
                    LineIcon("ellipsis.circle").accessibilityLabel("Actions")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(BarButtonStyle())
                .fixedSize()
                .help("Actions for the selected items")
                BarIconButton(title: "Info (⌘I)", symbol: "sidebar.right", isOn: store.showsInfo) { store.showsInfo.toggle() }
                    .accessibilityIdentifier("toolbar-info")
            }
            BarSearchField(text: $store.searchText, prompt: "Search files", focus: $searchFocused) {
                InstrumentMenu {
                    [.header("Search in")] + SearchScope.allCases.map { scope in
                        .choice(scope.title, checked: store.searchScope == scope) { store.searchScope = scope }
                    }
                } label: {
                    Text(store.searchScope.title).font(.subheadline).foregroundStyle(.inkSecondary)
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
        }
    }

    private var actions: SectionActions {
        SectionActions(
            newItemTitle: "New Folder",
            newItem: store.canCreateFolder ? { store.newFolder() } : nil,
            openItem: store.selection.isEmpty || !store.isLinkUsable ? nil : { store.open(ids: store.selection) },
            upload: store.canUpload ? { chooseUpload() } : nil,
            find: { searchFocused = true },
            refresh: store.isLinkUsable ? { store.refresh() } : nil,
            rename: store.canRename && !store.isSearchActive ? { store.beginRename() } : nil,
            quickLook: !store.selection.isEmpty ? { store.toggleQuickLook() } : nil,
            download: store.canDownload ? { store.downloadSelection() } : nil,
            share: store.canShare ? { store.requestShareLinks() } : nil,
            goBack: store.canGoBack ? { store.goBack() } : nil,
            goForward: store.canGoForward ? { store.goForward() } : nil,
            goUp: store.canGoUp ? { store.goUp() } : nil,
            newTab: store.availability.isAvailable ? { store.openTab() } : nil,
            closeTab: store.showsTabs ? { if let id = store.activeTabID { store.closeTab(id) } } : nil,
            nextTab: store.showsTabs ? { store.cycleTab(forward: true) } : nil,
            previousTab: store.showsTabs ? { store.cycleTab(forward: false) } : nil,
            getInfo: { store.showsInfo.toggle() },
            duplicate: store.canDuplicate ? { store.duplicateSelection() } : nil,
            compress: store.canCompress ? { store.compressSelection() } : nil,
            extract: store.canExtract ? { store.extractSelection() } : nil,
            newFolderWithSelection: store.canDuplicate ? { store.newFolderWithSelection() } : nil,
            delete: store.canModifySelection && store.renamingID == nil && !searchFocused ? { store.requestDelete() } : nil,
            copyPath: store.availability.isAvailable ? { store.copyPathnames() } : nil,
            pasteMoving: store.canPaste ? { store.pasteMoving() } : nil,
            goToFolder: store.isLinkUsable ? { store.isGoingToFolder = true } : nil,
            isFiles: true
        )
    }

    private func chooseUpload() {
        Task {
            let urls = await FilePanelBridge.chooseItemsForUpload(destinationName: store.currentName)
            if !urls.isEmpty { store.upload(urls) }
        }
    }

    // MARK: Helpers

    private var deleteAlert: InstrumentAlert? {
        guard let request = store.deleteRequest else { return nil }
        return InstrumentAlert(
            title: request.names.count == 1 ? "Delete “\(request.names[0])”?" : "Delete \(request.names.count) items?",
            message: "\(request.names.count == 1 ? "This item" : "These \(request.names.count) items") will be deleted from \(request.nasName). If the shared folder’s Recycle Bin is turned off, this is permanent and can’t be undone.",
            actions: [.cancel { store.deleteRequest = nil }, .destructive("Delete", identifier: "confirm-delete") { store.confirmDelete(request) }])
    }

    private var conflictAlert: InstrumentAlert? {
        guard let prompt = store.conflictPrompt else { return nil }
        return InstrumentAlert(
            title: prompt.title,
            message: conflictMessage(prompt),
            actions: [.cancel { store.resolveConflict(nil) }]
                + prompt.options.map { option in InstrumentAlert.Action(title: option.title) { store.resolveConflict(option) } })
    }

    private func conflictMessage(_ prompt: ConflictPrompt) -> String {
        let list = prompt.names.prefix(4).joined(separator: ", ") + (prompt.names.count > 4 ? ", …" : "")
        switch prompt.context {
        case .download: return "\(list)\n\nReplace overwrites the file on this Mac. Keep Both saves a numbered copy."
        case .upload: return "\(list)\n\nReplace overwrites the item on the NAS. Keep Both uploads a numbered copy. Skip leaves the existing item."
        case .copyMove: return "\(list)\n\nReplace overwrites the item at the destination. Skip leaves the existing item."
        }
    }

    private func itemsText(_ count: Int) -> String { count == 1 ? "1 Item" : "\(count) Items" }
}

/// Loading placeholder that always says what's loading. With a `delay`, it
/// stays invisible for fast loads so quick responses don't flash a spinner.
struct LoadingState: View {
    var text: String
    var delay: Duration = .zero
    @State private var isShown = false

    var body: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.regular)
            Text(text).foregroundStyle(.inkSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(isShown || delay == .zero ? 1 : 0)
        .accessibilityElement(children: .combine)
        .task {
            guard delay > .zero else { return }
            try? await Task.sleep(for: delay)
            isShown = true
        }
    }
}

/// A small spinner that appears only when work outlasts `delay`.
struct DelayedSpinner: View {
    var label: String
    var delay: Duration = .milliseconds(400)
    @State private var isShown = false

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .opacity(isShown ? 1 : 0)
            .accessibilityLabel(label)
            .accessibilityHidden(!isShown)
            .task {
                try? await Task.sleep(for: delay)
                isShown = true
            }
    }
}
