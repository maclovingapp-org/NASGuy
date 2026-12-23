import SwiftUI

/// Everything about one torrent, in its own resizable window: a live header,
/// then General, Files, Trackers, Peers and Options tabs. Opened by
/// double-clicking a task, from its context menu, or with All Details in the
/// details panel. Several can be open at once.
struct TorrentWindow: View {
    let taskID: String
    @Environment(AppStore.self) private var app
    @State private var store: TorrentDetailStore?

    var body: some View {
        Group {
            if let store {
                TorrentWindowContent(store: store)
            } else {
                Color.clear
            }
        }
        .frame(minWidth: 760, idealWidth: 900, minHeight: 540, idealHeight: 660)
        .containerBackground(Instrument.card, for: .window)
        // Menus, tooltips and dialogs drawn in the instrument style, as in the main window.
        .background(WindowBridge(onKeyChange: { _ in }, appearance: app.environment.overrides.appearance))
        .onAppear {
            let detail = TorrentDetailStore(taskID: taskID, app: app)
            store = detail
            detail.start()
            app.downloads?.detailWindowOpened()
        }
        .onDisappear {
            store?.stop()
            app.downloads?.detailWindowClosed()
        }
    }
}

private struct TorrentWindowContent: View {
    @Bindable var store: TorrentDetailStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let task = store.task {
                TorrentHeader(task: task, store: store)
                    .padding(.horizontal, Metrics.contentInset)
                    // The hidden title bar keeps its height above, clear of the window buttons.
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                HStack {
                    InstrumentSegments(options: TorrentDetailStore.Tab.allCases.map { ($0, title(for: $0)) }, selection: $store.tab)
                    Spacer()
                }
                .padding(.horizontal, Metrics.contentInset)
                .padding(.bottom, Metrics.cardGap)
                Group {
                    switch store.tab {
                    case .general: TorrentGeneralTab(task: task, store: store)
                    case .files: TorrentFilesTab(store: store)
                    case .trackers: TorrentTrackersTab(store: store)
                    case .peers: TorrentPeersTab(task: task, store: store)
                    case .options: TorrentOptionsTab(store: store)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .instrumentCard()
                .padding([.horizontal, .bottom], Metrics.contentInset)
            } else {
                InspectorPlaceholder(symbol: "arrow.down.circle", title: "This download is gone",
                                     message: "It was removed from Download Station, or NAS Guy is no longer connected.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(store.task?.title ?? "Torrent")
        // The menu bar's Pause, Resume and Refresh act on this torrent.
        .focusedSceneValue(\.sectionActions, SectionActions(
            refresh: { store.refreshNow() },
            pause: store.task?.status.isPausable == true ? { store.pauseOrResume() } : nil,
            resume: store.task?.status.isResumable == true ? { store.pauseOrResume() } : nil))
    }

    private func title(for tab: TorrentDetailStore.Tab) -> String {
        switch tab {
        case .files where store.filesState == .ready: "Files \(store.files.count)"
        case .trackers where store.trackersState == .ready: "Trackers \(store.trackers.count)"
        case .peers where store.peersState == .ready: "Peers \(store.peers.count)"
        default: tab.title
        }
    }
}

// MARK: - Header

private struct TorrentHeader: View {
    var task: DownloadTask
    var store: TorrentDetailStore

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(task.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Label(task.status.title, icon: task.status.symbol)
                        .font(.ui(.callout))
                        .foregroundStyle(task.status == .error ? Instrument.danger : Instrument.ink2)
                    if let progress = task.progress {
                        TickMeter(fraction: progress, height: 6)
                            .frame(maxWidth: 260)
                        Text(Format.percent(progress)).font(.mono(.callout)).foregroundStyle(Instrument.ink2)
                    }
                }
                if let error = task.errorDescription {
                    Text(error).font(.ui(.callout)).foregroundStyle(Instrument.danger)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 14) {
                Speed(label: "Down", icon: "arrow.down", value: task.downloadRate ?? 0)
                Speed(label: "Up", icon: "arrow.up", value: task.uploadRate ?? 0)
            }
            HStack(spacing: 8) {
                if task.status.isPausable || task.status.isResumable {
                    Button { store.pauseOrResume() } label: {
                        Label(task.status.isPausable ? "Pause" : "Resume", icon: task.status.isPausable ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(PillButtonStyle(kind: .secondary, height: 30))
                }
                Button(role: .destructive) { store.requestRemove() } label: { Label("Remove…", icon: "trash") }
                    .buttonStyle(PillButtonStyle(kind: .secondary, height: 30))
            }
            .labelStyle(CompactLabelStyle())
            .disabled(store.downloads?.pendingIDs.contains(task.id) ?? true)
        }
    }

    private struct Speed: View {
        var label: String
        var icon: String
        var value: Double

        var body: some View {
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 4) {
                    LineIcon(icon, size: 9)
                    Text(label).instrumentCaps()
                }
                .foregroundStyle(Instrument.ink2)
                Text(Format.rate(value))
                    .font(.mono(.body).weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(value > 0 ? Instrument.ink : Instrument.ink3)
                    .contentTransition(.numericText())
            }
            .frame(minWidth: 86, alignment: .trailing)
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - General

private struct TorrentGeneralTab: View {
    var task: DownloadTask
    var store: TorrentDetailStore

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: Metrics.cardGap) {
                VStack(alignment: .leading, spacing: 14) {
                    InspectorSection(title: "Transfer", isRuled: false) {
                        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                            DetailRow(label: "Total size", value: Format.bytes(task.size))
                            DetailRow(label: "Downloaded", value: Format.bytes(task.downloaded))
                            DetailRow(label: "Uploaded", value: Format.bytes(task.uploaded))
                            DetailRow(label: "Share ratio", value: ratio)
                            DetailRow(label: "Time left", value: task.eta.map { Format.duration($0) })
                            DetailRow(label: "Seeding for", value: task.seedingSeconds.flatMap { $0 > 0 ? Format.duration(TimeInterval($0)) : nil })
                        }
                    }
                    InspectorSection(title: "Pieces") {
                        VStack(alignment: .leading, spacing: 8) {
                            if let total = task.totalPieces {
                                let done = min(task.downloadedPieces ?? 0, total)
                                TickMeter(fraction: Double(done) / Double(max(total, 1)), height: 8)
                                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                                    DetailRow(label: "Have", value: "\(done.formatted()) of \(total.formatted())")
                                    DetailRow(label: "Piece size", value: task.size.map { Format.bytes($0 / Int64(max(total, 1))) })
                                }
                                Text("Download Station reports how many pieces are done, not which ones.")
                                    .font(.ui(.caption)).foregroundStyle(Instrument.ink3)
                            } else {
                                Text("Download Station hasn’t reported piece counts for this task.")
                                    .font(.ui(.callout)).foregroundStyle(Instrument.ink2)
                            }
                        }
                    }
                    InspectorSection(title: "Swarm") {
                        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                            DetailRow(label: "Peers", value: peers)
                            DetailRow(label: "Seeds", value: task.connectedSeeders?.formatted())
                            DetailRow(label: "Leechers", value: task.connectedLeechers?.formatted())
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 14) {
                    InspectorSection(title: "Identity", isRuled: false) {
                        VStack(alignment: .leading, spacing: 10) {
                            switch store.identityState {
                            case .ready:
                                if let identity = store.identity {
                                    CopyRow(label: "Info hash", value: identity.infoHash, store: store)
                                    CopyRow(label: "Magnet link", value: identity.magnet, store: store, lines: 3)
                                }
                            case .loading:
                                Text("Reading the torrent…").font(.ui(.callout)).foregroundStyle(Instrument.ink2)
                            default:
                                Text("The NAS didn’t provide this torrent’s metadata, so the hash and magnet link aren’t available.")
                                    .font(.ui(.callout)).foregroundStyle(Instrument.ink2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let uri = task.uri, !uri.lowercased().hasPrefix("magnet:") {
                                CopyRow(label: "Added from", value: uri, store: store)
                            }
                        }
                    }
                    InspectorSection(title: "Location") {
                        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                            DetailRow(label: "Saved to", value: task.destination.map { "/" + $0 })
                            DetailRow(label: "Files", value: store.filesState == .ready ? "\(store.wantedCount.formatted()) of \(store.files.count.formatted()) chosen" : nil)
                            DetailRow(label: "Source", value: task.sourceType.title)
                        }
                        if task.destination != nil {
                            Button { store.showInFiles() } label: { Label("Show in Files", icon: "folder") }
                                .labelStyle(CompactLabelStyle())
                                .buttonStyle(PillButtonStyle(kind: .secondary, height: 24))
                                .padding(.top, 8)
                        }
                    }
                    InspectorSection(title: "Dates") {
                        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                            DetailRow(label: "Added", value: task.createdAt?.formatted(date: .abbreviated, time: .shortened))
                            DetailRow(label: "Started", value: task.startedAt?.formatted(date: .abbreviated, time: .shortened))
                            DetailRow(label: "Completed", value: task.completedAt?.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(14)
        }
    }

    private var ratio: String? {
        guard let uploaded = task.uploaded, let downloaded = task.downloaded, downloaded > 0 else { return nil }
        return (Double(uploaded) / Double(downloaded)).formatted(.number.precision(.fractionLength(2)))
    }

    private var peers: String? {
        guard let connected = task.connectedPeers else { return nil }
        if let total = task.totalPeers { return "\(connected.formatted()) of \(total.formatted())" }
        return connected.formatted()
    }
}

/// A label over a selectable value with a Copy button.
private struct CopyRow: View {
    var label: String
    var value: String
    var store: TorrentDetailStore
    var lines = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.ui(.body)).foregroundStyle(.inkSecondary)
                Spacer()
                Button { store.copy(value, label: label) } label: {
                    Label(store.copied == label ? "Copied" : "Copy", icon: store.copied == label ? "checkmark" : "doc.on.doc")
                }
                .labelStyle(CompactLabelStyle())
                .buttonStyle(PillButtonStyle(kind: .secondary, height: 24))
                .accessibilityLabel("Copy \(label)")
            }
            Text(value)
                .font(.mono(.callout))
                .lineLimit(lines)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .foregroundStyle(Instrument.ink)
        }
    }
}

// MARK: - Section states

/// What a list tab shows while it can't show the list.
private struct SectionStateView: View {
    var state: TorrentDetailStore.SectionState
    var noun: String

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView().controlSize(.small)
            case .inactive:
                InspectorPlaceholder(symbol: "pause.circle", title: "Shown while downloading or seeding",
                                     message: "Download Station lists a torrent’s \(noun) only while it’s active. Resume it to see them.")
            case .unavailable:
                InspectorPlaceholder(symbol: "exclamationmark.circle", title: "Not available on this NAS",
                                     message: "This version of Download Station doesn’t share a torrent’s \(noun).")
            case .failed(let message):
                InspectorPlaceholder(symbol: "exclamationmark.triangle", title: "Couldn’t load the \(noun)", message: message)
            case .ready:
                EmptyView()
            }
        }
        .frame(maxWidth: 380)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Files

private struct TorrentFilesTab: View {
    @Bindable var store: TorrentDetailStore
    @State private var anchor: Int?
    @FocusState private var listFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)
            if store.filesState == .ready {
                header
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                            ForEach(store.fileGroups, id: \.folder) { group in
                                Section {
                                    if !store.collapsedFolders.contains(group.folder) {
                                        ForEach(group.files) { file in
                                            FileRow(file: file, store: store, indented: !group.folder.isEmpty,
                                                    isSelected: store.fileSelection.contains(file.index)) { select(file) }
                                                .id(file.index)
                                        }
                                    }
                                } header: {
                                    if !group.folder.isEmpty { FolderRow(folder: group.folder, files: group.files, store: store) }
                                }
                            }
                            if store.visibleFiles.isEmpty {
                                Text("No files match “\(store.fileQuery)”.")
                                    .font(.ui(.body)).foregroundStyle(Instrument.ink2)
                                    .frame(maxWidth: .infinity).padding(.top, 30)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 10)
                    }
                    .focusable()
                    .focusEffectDisabled()
                    .focused($listFocused)
                    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                        guard let index = store.moveFileSelection(down: press.key == .downArrow, extending: press.modifiers.contains(.shift)) else { return .ignored }
                        scroller.scrollTo(index)
                        return .handled
                    }
                    .onKeyPress(.space) { store.toggleSelectedFiles() ? .handled : .ignored }
                    .onKeyPress(.escape) {
                        guard !store.fileSelection.isEmpty else { return .ignored }
                        store.fileSelection = []
                        return .handled
                    }
                }
            } else {
                SectionStateView(state: store.filesState, noun: "files")
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            TextField("Filter files", text: $store.fileQuery)
                .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 240)
            if store.filesState == .ready {
                Text("\(store.wantedCount.formatted()) of \(store.files.count.formatted()) files, \(Format.bytes(store.wantedSize))")
                    .font(.ui(.callout)).foregroundStyle(Instrument.ink2)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            let selected = Array(store.fileSelection).sorted()
            if !selected.isEmpty {
                Text("\(selected.count) selected").font(.ui(.callout)).foregroundStyle(Instrument.ink2)
                Button("Download") { store.setWanted(true, indexes: selected) }
                Button("Skip") { store.setWanted(false, indexes: selected) }
                InstrumentMenu {
                    TorrentFilePriority.allCases.map { priority in
                        .button(priority.title) { store.setPriority(priority, indexes: selected) }
                    }
                } label: {
                    Text("Priority")
                }
                .fixedSize()
            }
        }
        .buttonStyle(PillButtonStyle(kind: .secondary, height: 26))
    }

    private var header: some View {
        HStack(spacing: 10) {
            let wanted = store.visibleFiles.filter(\.wanted).count
            InstrumentCheckbox(value: wanted == 0 ? .off : wanted == store.visibleFiles.count ? .on : .mixed, label: "All files") {
                store.setWanted(wanted != store.visibleFiles.count, indexes: store.visibleFiles.map(\.index))
            }
            Text("Name").instrumentCaps().frame(maxWidth: .infinity, alignment: .leading)
            Text("Size").instrumentCaps().frame(width: 80, alignment: .trailing)
            Text("Progress").instrumentCaps().frame(width: 150, alignment: .leading)
            Text("Priority").instrumentCaps().frame(width: 84, alignment: .leading)
        }
        .foregroundStyle(Instrument.ink2)
        .padding(.horizontal, 22)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) {
            Divider().padding(.horizontal, 14)
        }
    }

    private func select(_ file: TorrentFile) {
        listFocused = true
        let flags = NSEvent.modifierFlags
        let visible = store.visibleFiles
        if flags.contains(.command) {
            if store.fileSelection.contains(file.index) { store.fileSelection.remove(file.index) } else { store.fileSelection.insert(file.index) }
            anchor = file.index
        } else if flags.contains(.shift), let anchor,
                  let from = visible.firstIndex(where: { $0.index == anchor }), let to = visible.firstIndex(where: { $0.index == file.index }) {
            store.fileSelection = Set(visible[min(from, to)...max(from, to)].map(\.index))
        } else {
            store.fileSelection = store.fileSelection == [file.index] ? [] : [file.index]
            anchor = file.index
        }
    }
}

private struct FolderRow: View {
    var folder: String
    var files: [TorrentFile]
    var store: TorrentDetailStore

    var body: some View {
        let collapsed = store.collapsedFolders.contains(folder)
        let wanted = files.filter(\.wanted).count
        HStack(spacing: 10) {
            InstrumentCheckbox(value: wanted == 0 ? .off : wanted == files.count ? .on : .mixed, label: folder) {
                store.setWanted(wanted != files.count, indexes: files.map(\.index))
            }
            Button {
                if collapsed { store.collapsedFolders.remove(folder) } else { store.collapsedFolders.insert(folder) }
            } label: {
                HStack(spacing: 6) {
                    LineIcon(collapsed ? "chevron.right" : "chevron.down", size: 9).frame(width: 10)
                    LineIcon("folder", size: 12)
                    Text(folder).font(.ui(.body).weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text("\(files.count)").font(.mono(.caption)).foregroundStyle(Instrument.ink3)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(folder), \(files.count) files, \(collapsed ? "collapsed" : "expanded")")
            Text(Format.bytes(files.compactMap(\.size).reduce(0, +)))
                .font(.mono(.callout)).foregroundStyle(Instrument.ink2)
                .frame(width: 80, alignment: .trailing)
            Spacer().frame(width: 150 + 84 + 10)
        }
        .foregroundStyle(Instrument.ink)
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(Instrument.card)
    }
}

private struct FileRow: View {
    var file: TorrentFile
    var store: TorrentDetailStore
    var indented: Bool
    var isSelected: Bool
    var onSelect: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            InstrumentCheckbox(value: file.wanted ? .on : .off, label: file.fileName) {
                store.setWanted(!file.wanted, indexes: [file.index])
            }
            Text(file.fileName)
                .font(.ui(.body))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(file.wanted ? Instrument.ink : Instrument.ink3)
                .padding(.leading, indented ? 16 : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
                .instrumentHelp(file.name)
            Text(Format.bytes(file.size))
                .font(.mono(.callout)).foregroundStyle(Instrument.ink2)
                .frame(width: 80, alignment: .trailing)
            HStack(spacing: 6) {
                TickMeter(fraction: file.wanted ? file.progress : nil, height: 5)
                Text(file.wanted ? Format.percent(file.progress) : "Skipped")
                    .font(.mono(.caption)).foregroundStyle(Instrument.ink2)
                    .frame(width: 44, alignment: .trailing)
            }
            .frame(width: 150)
            InstrumentMenu {
                TorrentFilePriority.allCases.map { priority in
                    .choice(priority.title, checked: file.priority == priority) { store.setPriority(priority, indexes: [file.index]) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(file.priority.title).font(.ui(.callout))
                    LineIcon("chevron.up.chevron.down", size: 8).foregroundStyle(Instrument.ink3)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Priority, \(file.priority.title)")
            .disabled(!file.wanted)
            .frame(width: 84, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(isSelected ? Instrument.selectedRow : (isHovered ? Instrument.well : .clear),
                    in: RoundedRectangle(cornerRadius: Instrument.rowRadius, style: .continuous))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { onSelect() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(file.fileName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "Select") { onSelect() }
    }
}

// MARK: - Trackers

private struct TorrentTrackersTab: View {
    @Bindable var store: TorrentDetailStore

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(summary).font(.ui(.callout)).foregroundStyle(Instrument.ink2)
                Spacer()
                Button { store.isAddingTrackers = true } label: { Label("Add Trackers…", icon: "plus") }
                Button(role: .destructive) { store.removeSelectedTrackers() } label: { Label("Remove", icon: "trash") }
                    .disabled(store.trackerSelection.isEmpty)
            }
            .labelStyle(CompactLabelStyle())
            .buttonStyle(PillButtonStyle(kind: .secondary, height: 26))
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)
            if store.trackersState == .ready {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(store.trackers) { tracker in
                            TrackerRow(tracker: tracker, isSelected: store.trackerSelection.contains(tracker.url)) {
                                if NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.shift) {
                                    if store.trackerSelection.contains(tracker.url) { store.trackerSelection.remove(tracker.url) }
                                    else { store.trackerSelection.insert(tracker.url) }
                                } else {
                                    store.trackerSelection = store.trackerSelection == [tracker.url] ? [] : [tracker.url]
                                }
                            }
                        }
                        if store.trackers.isEmpty {
                            Text("No trackers. This torrent finds peers through DHT and peer exchange only.")
                                .font(.ui(.body)).foregroundStyle(Instrument.ink2).padding(.top, 30)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                }
            } else {
                SectionStateView(state: store.trackersState, noun: "trackers")
            }
        }
        .instrumentSheet(isPresented: $store.isAddingTrackers) {
            AddTrackersSheet(existing: Set(store.trackers.map(\.url)),
                             add: { store.addTrackers(from: $0) }, close: { store.isAddingTrackers = false })
                .nasGuySheet()
        }
    }

    private var summary: String {
        guard store.trackersState == .ready else { return "" }
        let working = store.trackers.filter { TrackerRow.isWorking($0) }.count
        return "\(store.trackers.count) trackers, \(working) working"
    }
}

private struct TrackerRow: View {
    var tracker: TorrentTracker
    var isSelected: Bool
    var onSelect: () -> Void
    @State private var isHovered = false

    static func isWorking(_ tracker: TorrentTracker) -> Bool {
        guard let status = tracker.status?.lowercased() else { return false }
        return ["success", "ok", "working", "updated"].contains { status.contains($0) }
    }

    var body: some View {
        let working = Self.isWorking(tracker)
        HStack(spacing: 12) {
            Circle()
                .fill(working ? Palette.success : (tracker.status == nil ? Instrument.ink3 : Instrument.danger))
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(tracker.host).font(.ui(.body).weight(.medium)).lineLimit(1)
                Text(tracker.url).font(.mono(.caption)).foregroundStyle(Instrument.ink2).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(tracker.status ?? "—")
                .font(.ui(.callout))
                .foregroundStyle(working ? Instrument.ink2 : Instrument.danger)
                .lineLimit(2)
                .frame(width: 150, alignment: .leading)
            stat("Seeds", tracker.seeds)
            stat("Peers", tracker.peers)
            VStack(alignment: .trailing, spacing: 2) {
                Text("Next").instrumentCaps().foregroundStyle(Instrument.ink3)
                Text(tracker.nextUpdate.map { $0 > 0 ? Format.duration(TimeInterval($0)) : "now" } ?? "—")
                    .font(.mono(.callout)).foregroundStyle(Instrument.ink2)
            }
            .frame(width: 80, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .background(isSelected ? Instrument.selectedRow : (isHovered ? Instrument.well : .clear),
                    in: RoundedRectangle(cornerRadius: Instrument.rowRadius, style: .continuous))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { onSelect() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
    }

    private func stat(_ label: String, _ value: Int?) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(label).instrumentCaps().foregroundStyle(Instrument.ink3)
            Text(value.map { $0.formatted() } ?? "—").font(.mono(.callout))
        }
        .frame(width: 52, alignment: .trailing)
    }
}

private struct AddTrackersSheet: View {
    @State private var text = ""
    var existing: Set<String>
    var add: (String) -> Void
    var close: () -> Void

    var body: some View {
        let urls = TorrentDetailStore.trackerURLs(in: text).filter { !existing.contains($0) }
        VStack(alignment: .leading, spacing: 12) {
            SheetHeader(title: "Add Trackers", message: "Paste tracker addresses, one per line. HTTP, HTTPS and UDP announce URLs are accepted.", symbol: "plus")
            InstrumentTextEditor(text: $text, minHeight: 140, font: .mono(.body))
            HStack {
                Text(urls.isEmpty ? "No new tracker addresses yet." : "\(urls.count) new tracker\(urls.count == 1 ? "" : "s")")
                    .font(.ui(.callout)).foregroundStyle(Instrument.ink2)
                Spacer()
                Button("Cancel") { close() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                Button("Add") { add(text) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .disabled(urls.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

// MARK: - Peers

private struct TorrentPeersTab: View {
    var task: DownloadTask
    var store: TorrentDetailStore

    var body: some View {
        VStack(spacing: 0) {
            if store.peersState == .ready {
                HStack(spacing: 10) {
                    Text("Address").instrumentCaps().frame(maxWidth: .infinity, alignment: .leading)
                    Text("Client").instrumentCaps().frame(width: 190, alignment: .leading)
                    Text("Has").instrumentCaps().frame(width: 130, alignment: .leading)
                    Text("Down").instrumentCaps().frame(width: 84, alignment: .trailing)
                    Text("Up").instrumentCaps().frame(width: 84, alignment: .trailing)
                }
                .foregroundStyle(Instrument.ink2)
                .padding(.horizontal, 22)
                .padding(.top, 12)
                .padding(.bottom, 6)
                .overlay(alignment: .bottom) { Divider().padding(.horizontal, 14) }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.peers) { peer in PeerRow(peer: peer) }
                        if store.peers.isEmpty {
                            Text("No peers connected right now.")
                                .font(.ui(.body)).foregroundStyle(Instrument.ink2).padding(.top, 30)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                }
            } else {
                SectionStateView(state: store.peersState, noun: "peers")
            }
        }
    }
}

private struct PeerRow: View {
    var peer: TorrentPeer

    var body: some View {
        HStack(spacing: 10) {
            Text(peer.address).font(.mono(.callout)).lineLimit(1).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(peer.client ?? "—").font(.ui(.body)).foregroundStyle(Instrument.ink2).lineLimit(1)
                .frame(width: 190, alignment: .leading)
            HStack(spacing: 6) {
                TickMeter(fraction: peer.progress, height: 5)
                Text(Format.percent(peer.progress)).font(.mono(.caption)).foregroundStyle(Instrument.ink2).frame(width: 36, alignment: .trailing)
            }
            .frame(width: 130)
            rate(peer.downloadRate)
            rate(peer.uploadRate)
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .accessibilityElement(children: .combine)
    }

    private func rate(_ value: Double?) -> some View {
        Text(value.map { $0 > 0 ? Format.rate($0) : "—" } ?? "—")
            .font(.mono(.callout))
            .foregroundStyle((value ?? 0) > 0 ? Instrument.ink : Instrument.ink3)
            .frame(width: 84, alignment: .trailing)
    }
}

// MARK: - Options

private struct TorrentOptionsTab: View {
    @Bindable var store: TorrentDetailStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch store.settingsState {
                case .ready:
                    InspectorSection(title: "Speed", isRuled: false) {
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                            field("Download limit", value: $store.draft.maxDownloadRate, unit: "KB/s", hint: "0 means no limit")
                            field("Upload limit", value: $store.draft.maxUploadRate, unit: "KB/s", hint: "0 means no limit")
                            field("Maximum peers", value: $store.draft.maxPeers, unit: "peers", hint: nil)
                        }
                    }
                    InspectorSection(title: "Seeding") {
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                            field("Stop at share ratio", value: $store.draft.seedingRatio, unit: "%", hint: "100% = uploaded as much as downloaded")
                            field("Stop after", value: $store.draft.seedingMinutes, unit: "minutes", hint: "0 keeps seeding")
                        }
                    }
                    Text("These apply to this torrent only, as in Download Station’s own task settings. Global limits in Download Station still apply.")
                        .font(.ui(.callout)).foregroundStyle(Instrument.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Revert") { store.revertSettings() }
                            .buttonStyle(PillButtonStyle(kind: .secondary))
                            .disabled(!store.hasUnsavedSettings || store.isSaving)
                        Button(store.isSaving ? "Saving…" : "Save") { store.saveSettings() }
                            .buttonStyle(PillButtonStyle(kind: .primary))
                            .keyboardShortcut("s", modifiers: .command)
                            .disabled(!store.hasUnsavedSettings || store.isSaving)
                    }
                default:
                    SectionStateView(state: store.settingsState, noun: "settings")
                        .frame(height: 300)
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func field(_ title: String, value: Binding<Int?>, unit: String, hint: String?) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(title).font(.ui(.body)).foregroundStyle(Instrument.ink2)
                .frame(width: 150, alignment: .leading)
            HStack(spacing: 8) {
                TextField(title, value: value, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder)
                    .font(.mono(.body))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 96)
                    .labelsHidden()
                Text(unit).font(.ui(.callout)).foregroundStyle(Instrument.ink2)
                if let hint { Text(hint).font(.ui(.caption)).foregroundStyle(Instrument.ink3).lineLimit(1) }
            }
        }
    }
}
