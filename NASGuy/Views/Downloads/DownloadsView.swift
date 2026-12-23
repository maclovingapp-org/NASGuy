import SwiftUI

/// The Downloads section: speeds, the task table, the info panel, and actions.
/// Torrent files and links dropped anywhere on it open Add Download.
struct DownloadsView: View {
    @Bindable var store: DownloadStore
    @Environment(AppStore.self) private var app
    @FocusState private var searchFocused: Bool
    @State private var isDropTargeted = false
    @AppStorage("downloads.showsInfo") private var showsInfo = true

    var body: some View {
        VStack(spacing: 0) {
            topBar
            VStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if store.isAvailable, store.hasLoaded { DownloadStatusBar(store: store) }
            }
            .detailsPanel(isShown: showsInfo && store.isAvailable) { DownloadInspectorView(store: store) }
        }
        .focusedSceneValue(\.sectionActions, actions)
        .instrumentSheet(isPresented: $store.isAddingDownload) {
            AddDownloadSheet(store: store).nasGuySheet()
        }
        .instrumentSheet(isPresented: $store.isEditingSettings) { DownloadSettingsSheet(store: store).nasGuySheet() }
        .instrumentSheet(isPresented: $store.isChoosingDestination) {
            RemoteFolderPicker(files: store.connection.files, title: "Change Download Folder", actionTitle: "Choose",
                               startPath: store.movableTasks.first?.destination.map { "/" + $0 } ?? RemotePath.root) { store.changeDestination(to: $0) }
                onCancel: { store.isChoosingDestination = false }
        }
        .instrumentSheet(item: $store.deleteRequest) { request in
            DeleteDownloadSheet(request: request) { store.confirmDelete($0) } onCancel: { store.deleteRequest = nil }
        }
        .dropDestination(for: URL.self) { urls, _ in store.acceptDrop(urls) } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted, store.canAdd {
                RoundedRectangle(cornerRadius: Instrument.containerRadius).strokeBorder(Instrument.accent, lineWidth: 3).allowsHitTesting(false)
            }
        }
        .onAppear { store.start(); store.visibilityChanged() }
        .task { await store.loadSettings() }
        .onDisappear { store.visibilityChanged() }
        // A container, so this ID doesn't replace those of the controls inside.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("downloads-view")
    }

    @ViewBuilder
    private var content: some View {
        if !store.isAvailable {
            InstrumentEmptyState {
                Label(unavailableTitle, icon: "arrow.down.circle.dotted")
            } description: {
                Text(unavailableMessage)
            }
            .accessibilityIdentifier("downloads-unavailable")
        } else if !store.hasLoaded {
            LoadingState(text: "Loading Download Station tasks…", delay: .milliseconds(300))
        } else if let error = store.loadError, store.tasks.isEmpty {
            InstrumentEmptyState {
                Label(error.title, icon: "exclamationmark.triangle")
            } description: {
                Text(error.message)
            } actions: {
                Button("Try Again") { store.refresh() }
            }
        } else {
            // The speeds stay on screen whatever the list shows.
            VStack(spacing: 10) {
                SpeedStrip(store: store).padding(.horizontal, Metrics.contentInset)
                taskList
            }
        }
    }

    @ViewBuilder
    private var taskList: some View {
        if store.tasks.isEmpty {
            InstrumentEmptyState {
                Label("No downloads", icon: "arrow.down.circle")
            } description: {
                Text("Drop a torrent file or a link here, or add one, and your NAS will download it.")
            } actions: {
                Button("Add Download…") { store.isAddingDownload = true }
                    .disabled(!store.canAdd)
            }
            .accessibilityIdentifier("no-downloads")
        } else if store.visibleTasks.isEmpty {
            InstrumentEmptyState {
                Label("No \(store.filter.title.lowercased()) downloads", icon: "line.3.horizontal.decrease.circle")
            } description: {
                Text(store.searchText.isEmpty ? "Try another filter." : "Nothing matches “\(store.searchText)”.")
            } actions: {
                Button("Show All") { store.filter = .all; store.searchText = "" }
            }
        } else {
            DownloadTable(store: store, onShowInFiles: showInFiles)
        }
    }

    /// Opens a finished task's folder in Files.
    private func showInFiles(_ task: DownloadTask) {
        guard let destination = task.destination else { return }
        app.section = .files
        app.files?.navigate(to: "/" + destination)
    }

    private var unavailableTitle: String {
        if case .unavailable(.packageNotInstalled) = store.availability { return "Download Station isn’t installed" }
        return "Downloads aren’t available"
    }

    private var unavailableMessage: String {
        switch store.availability {
        case .unavailable(.packageNotInstalled):
            "Install Download Station from DSM’s Package Center to manage downloads here. Files and System keep working."
        case .unavailable(.permissionDenied):
            "This account doesn’t have permission to use Download Station. An administrator can allow it in DSM."
        default:
            store.availability.summary + "."
        }
    }

    private var topBar: some View {
        TopBar {
            BarTitle(title: "Downloads", subtitle: store.hasLoaded ? store.statusBreakdown : "")
            Spacer(minLength: 8)
            Button { store.isAddingDownload = true } label: {
                Label("Add", systemImage: "plus").padding(.horizontal, 4).frame(height: Metrics.barControlHeight - 12)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .disabled(!store.canAdd)
            .help("Add a download (⌘N)")
            .accessibilityLabel("Add Download")
            .accessibilityIdentifier("toolbar-add-download")
            BarGroup {
                BarIconButton(title: "Resume (⌥⌘R)", symbol: "play.fill") { store.resumeSelected() }
                    .disabled(!store.canResume)
                    .accessibilityIdentifier("toolbar-resume")
                BarIconButton(title: "Pause (⌥⌘P)", symbol: "pause.fill") { store.pauseSelected() }
                    .disabled(!store.canPause)
                    .accessibilityIdentifier("toolbar-pause")
                BarIconButton(title: "Remove…", symbol: "trash") { store.requestDelete() }
                    .disabled(!store.canDelete)
            }
            BarGroup {
                BarMenu(title: "More", symbol: "ellipsis.circle", help: "All downloads") {
                    [.button("Pause All", symbol: "pause", disabled: !store.canPauseAll) { store.pauseAll() },
                     .button("Resume All", symbol: "play", disabled: !store.canResumeAll) { store.resumeAll() },
                     .button("Remove Completed…", symbol: "trash", disabled: store.finishedTasks.isEmpty || !store.canAdd) { store.requestRemoveFinished() },
                     .divider,
                     .button("Speed Limits and Schedule…", symbol: "gauge.with.dots.needle.50percent", disabled: !store.canChangeSettings) { store.isEditingSettings = true },
                     .divider,
                     .button("Refresh", symbol: "arrow.clockwise") { store.refresh() }]
                }
                .accessibilityIdentifier("toolbar-downloads-more")
                BarIconButton(title: "Info (⌘I)", symbol: "sidebar.right", isOn: showsInfo) { showsInfo.toggle() }
            }
            BarSearchField(text: $store.searchText, prompt: "Filter downloads", focus: $searchFocused)
        }
    }

    private var actions: SectionActions {
        SectionActions(
            newItemTitle: "Add Download…",
            newItem: store.canAdd ? { store.isAddingDownload = true } : nil,
            find: { searchFocused = true },
            refresh: { store.refresh() },
            pause: store.canPause ? { store.pauseSelected() } : nil,
            resume: store.canResume ? { store.resumeSelected() } : nil,
            getInfo: { showsInfo.toggle() },
            delete: store.canDelete && !searchFocused ? { store.requestDelete() } : nil
        )
    }
}

/// How many downloads are listed, and the share ratio, as in Files' status bar.
private struct DownloadStatusBar: View {
    var store: DownloadStore

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Text(text)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.inkSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
        }
    }

    private var text: String {
        let shown = store.visibleTasks.count
        var parts = [store.selection.isEmpty ? (shown == 1 ? "1 download" : "\(shown.formatted()) downloads")
                                             : "\(store.selection.count.formatted()) of \(shown.formatted()) selected"]
        if let ratio = store.shareRatio { parts.append("share ratio \(ratio.formatted(.number.precision(.fractionLength(2))))") }
        if store.serverSettings?.hasLimits == true { parts.append("speed limits on") }
        return parts.joined(separator: ", ")
    }
}

/// Icon and title with tight spacing (status lines, rates).
struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.iconSize(10)
            configuration.title
        }
    }
}
