import SwiftUI

/// The sidebar: the active NAS, the app's areas, the current area's own links
/// (favorites and shared folders, download filters, or the parts of the System
/// page), transfer activity, and free space.
struct SidebarView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The window's close, minimize and zoom buttons sit in this strip;
            // nothing scrolls under them. Dragging it moves the window.
            Color.clear
                .frame(height: Metrics.trafficLightsInset)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .simultaneousGesture(TapGesture(count: 2).onEnded { NSApp.keyWindow?.doTitleBarDoubleClick() })
                .allowsWindowActivationEvents(true)
                .accessibilityHidden(true)
            ConnectionSwitcher()
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(AppSection.allCases) { section in AreaRow(section: section) }
                    if store.connection != nil { areaLinks }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                if store.transfers.hasActivity || store.transfers.failedCount > 0 { TransferSidebarRow() }
                // System shows storage in full, so it's left out there.
                if store.section != .system, let volumes = store.system?.storage?.volumes {
                    ForEach(volumes.prefix(2)) { SidebarVolume(volume: $0) }
                }
                #if DEBUG
                if let mode = store.environment.fixtureMode { FixtureModeBadge(mode: mode) }
                #endif
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 18)
        }
    }

    @ViewBuilder
    private var areaLinks: some View {
        switch store.section {
        case .files:
            if let files = store.files, !files.sharePaths.isEmpty {
                FavoriteFolders(files: files)
                SidebarHeading(title: "Shared Folders")
                ForEach(files.sharePaths, id: \.self) { FolderRow(path: $0, files: files, isFavorite: false) }
            }
        case .downloads:
            if let downloads = store.downloads, downloads.isAvailable {
                SidebarHeading(title: "Status")
                ForEach(DownloadFilter.allCases) { DownloadFilterRow(filter: $0, downloads: downloads) }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("download-filter")
            }
        case .system:
            SidebarHeading(title: "On This Page")
            ForEach(SystemAnchor.allCases) { anchor in
                SidebarItem(title: anchor.title, symbol: anchor.symbol,
                            isSelected: (store.systemAnchor ?? SystemAnchor.overview.rawValue) == anchor.rawValue) {
                    store.systemAnchor = anchor.rawValue
                }
            }
        }
    }
}

/// The parts of the System page the sidebar can jump to.
enum SystemAnchor: String, CaseIterable, Identifiable {
    case overview, performance, storage, power
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .overview: "info.circle"
        case .performance: "waveform.path.ecg"
        case .storage: "internaldrive"
        case .power: "power"
        }
    }
}

/// Files, Downloads or System.
private struct AreaRow: View {
    @Environment(AppStore.self) private var store
    let section: AppSection

    var body: some View {
        SidebarItem(title: section.title, symbol: section.symbol, isSelected: isCurrent && !hasChosenRow,
                    isCurrentArea: isCurrent && hasChosenRow) {
            store.section = section
        } trailing: {
            badge
        }
        .disabled(store.connection == nil)
        .accessibilityIdentifier("sidebar-\(section.rawValue)")
    }

    private var isCurrent: Bool { store.section == section }
    /// Whether a row below already shows where you are.
    private var hasChosenRow: Bool {
        guard section == .files, let files = store.files else { return section != .files }
        return files.favorites.contains(files.currentPath) || files.sharePaths.contains { RemotePath.isWithin(files.currentPath, ancestor: $0) }
    }

    @ViewBuilder
    private var badge: some View {
        switch section {
        case .downloads:
            if let active = store.downloads?.activeCount, active > 0 {
                SidebarCount(count: active).accessibilityLabel("\(active) active")
            }
        case .system:
            if let system = store.system, system.overall.state >= .attention, system.overall.state != .unknown {
                LineIcon("exclamationmark.triangle.fill", size: 11)
                    .foregroundStyle(system.overall.state.color)
                    .accessibilityLabel("Needs attention")
            }
        case .files:
            EmptyView()
        }
    }
}

private struct SidebarCount: View {
    var count: Int
    var color: Color = Instrument.ink2

    var body: some View {
        Text(count.formatted()).font(.subheadline).monospacedDigit().foregroundStyle(color)
    }
}

/// Folders pinned by the user. Dragging a folder onto the heading pins it.
private struct FavoriteFolders: View {
    let files: FileBrowserStore
    @State private var isTargeted = false

    var body: some View {
        Group {
            SidebarHeading(title: "Favorites")
            if files.favorites.isEmpty {
                Text("Drag folders here")
                    .foregroundStyle(.inkTertiary)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .contentShape(.rect)
            }
        }
        .background(isTargeted ? Palette.wash(Instrument.accent) : .clear, in: .rect(cornerRadius: Instrument.rowRadius))
        .dropDestination(for: RemoteDragItem.self) { items, _ in
            let folders = items.filter(\.isDirectory).map(\.path)
            files.addFavorites(folders)
            return !folders.isEmpty
        } isTargeted: { isTargeted = $0 }
        ForEach(files.favorites, id: \.self) { FolderRow(path: $0, files: files, isFavorite: true) }
    }
}

/// A folder as a quick link into Files. Dropping items on it moves or uploads
/// them there.
private struct FolderRow: View {
    let path: String
    let files: FileBrowserStore
    var isFavorite: Bool

    var body: some View {
        SidebarItem(title: RemotePath.lastComponent(path), symbol: isFavorite ? "folder" : "externaldrive", isSelected: isCurrent) {
            files.navigate(to: path)
        }
        .folderDropTarget(path, store: files)
        .contextMenu {
            Button("Open in New Tab") { files.openTab(path) }
            if isFavorite {
                Button("Remove from Sidebar") { files.removeFavorite(path) }
            } else if !files.favorites.contains(path) {
                Button("Add to Favorites") { files.addFavorites([path]) }
            }
        }
        .help(path)
    }

    /// Only one row is marked: a favorite when it's exactly the open folder,
    /// otherwise the shared folder it's in.
    private var isCurrent: Bool {
        if files.favorites.contains(files.currentPath) { return isFavorite && files.currentPath == path }
        return !isFavorite && RemotePath.isWithin(files.currentPath, ancestor: path)
    }
}

/// A Downloads status with its live count.
private struct DownloadFilterRow: View {
    let filter: DownloadFilter
    let downloads: DownloadStore

    var body: some View {
        let count = downloads.count(for: filter)
        SidebarItem(title: filter.title, symbol: filter.symbol, isSelected: downloads.filter == filter) {
            downloads.filter = filter
        } trailing: {
            SidebarCount(count: count, color: filter == .failed && count > 0 ? Instrument.danger : Instrument.ink2)
        }
        .accessibilityLabel("\(filter.title), \(count)")
    }
}

/// Free space on a volume, with a thin bar of how full it is.
private struct SidebarVolume: View {
    let volume: StorageVolume

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(volume.name)
                Spacer(minLength: 4)
                if let available = volume.availableBytes {
                    Text("\(Format.bytes(available)) free").foregroundStyle(.inkSecondary)
                }
            }
            .font(.subheadline)
            .lineLimit(1)
            CapacityBar(fraction: volume.utilization, health: volume.capacityHealth ?? .unknown, height: 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume \(volume.name)")
        .accessibilityValue([volume.availableBytes.map { "\(Format.bytes($0)) free" },
                             volume.utilization.map { "\(Format.percent($0)) full" }].compactMap { $0 }.joined(separator: ", "))
    }
}
