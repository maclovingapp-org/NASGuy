import SwiftUI

/// The right-click menu for the clicked items, or for the folder's empty space.
/// Also used as the More menu in the top bar.
struct FileContextMenu: View {
    @Bindable var store: FileBrowserStore
    var ids: Set<RemoteFile.ID>
    var isSearchResult: Bool

    var body: some View {
        if ids.isEmpty { folderItems } else { selectionItems }
    }

    @ViewBuilder
    private var folderItems: some View {
        Button("New Folder", systemImage: "folder.badge.plus") { store.newFolder() }.disabled(!store.canCreateFolder)
        Divider()
        Button("Get Info", systemImage: "info.circle") { store.showsInfo = true }
        Button("Paste", systemImage: "clipboard") { store.paste() }.disabled(!store.canPaste)
        Button("Move Items Here") { store.pasteMoving() }.disabled(!store.canPaste)
        Divider()
        SortMenu(store: store)
        Button("Copy Path", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { store.copyPathnames() }
        if !store.isAtRoot, !store.favorites.contains(store.currentPath) {
            Button("Add to Sidebar", systemImage: "sidebar.left") { store.addFavorites([store.currentPath]) }
        }
        Divider()
        Button("Refresh", systemImage: "arrow.clockwise") { store.refresh() }
    }

    @ViewBuilder
    private var selectionItems: some View {
        let items = store.listedItems.filter { ids.contains($0.id) }
        let single = items.count == 1 ? items.first : nil
        let hasShare = items.contains(where: \.isShare)
        let folders = items.filter(\.isDirectory).map(\.path)
        if let single {
            Button("Open", systemImage: "arrow.up.right") { store.open(single) }
            if !single.isDirectory { OpenWithMenu(store: store, item: single) }
            if single.isDirectory {
                Button("Open in New Tab", systemImage: "plus.square.on.square") { store.openTab(single.path) }
            }
            if isSearchResult {
                Button("Show in Enclosing Folder", systemImage: "folder") { store.reveal(single) }
            }
            Divider()
        }
        if single == nil { Button("Open", systemImage: "arrow.up.right") { store.open(items) } }
        Button("Quick Look", systemImage: "eye") { select { store.previewSelection() } }
        Button("Get Info", systemImage: "info.circle") { select { store.showsInfo = true } }
        if !hasShare {
            if single != nil, !isSearchResult {
                Button("Rename", systemImage: "pencil") { select { store.beginRename() } }
            }
            if !isSearchResult {
                Button("Duplicate", systemImage: "plus.square.on.square") { select { store.duplicateSelection() } }
                if store.canCompress {
                    Button(single.map { "Compress “\($0.name)”" } ?? "Compress \(items.count) Items", systemImage: "archivebox") { select { store.compressSelection() } }
                }
                if items.allSatisfy(\.isArchive), store.canExtract {
                    Button("Extract", systemImage: "archivebox.fill") { select { store.extractSelection() } }
                }
                if items.count > 1 {
                    Button("New Folder with Selection (\(items.count) Items)", systemImage: "folder.badge.plus") { select { store.newFolderWithSelection() } }
                }
            }
        }
        Divider()
        Button("Copy", systemImage: "document.on.document") { select { store.copySelection(cut: false) } }
        if !hasShare {
            Button("Cut", systemImage: "scissors") { select { store.copySelection(cut: true) } }
        }
        Button("Copy Path") { select { store.copyPathnames() } }
        Button("Copy To…") { select { store.requestCopyMove(move: false) } }
        if !hasShare {
            Button("Move To…") { select { store.requestCopyMove(move: true) } }
        }
        Divider()
        Button("Download…", systemImage: "arrow.down.to.line") { select { store.downloadSelection() } }
        if store.supportsSharing {
            Button("Create Share Link…", systemImage: "link") { select { store.requestShareLinks() } }
        }
        if !folders.isEmpty, folders.count == items.count {
            Button("Add to Sidebar", systemImage: "sidebar.left") { store.addFavorites(folders) }
        }
        if !hasShare {
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { select { store.requestDelete() } }
        }
    }

    /// Acts on the clicked items, selecting them first if they aren't.
    private func select(_ action: () -> Void) {
        if !ids.isSubset(of: store.selection) { store.selection = ids }
        action()
    }
}

/// The apps on this Mac that open a file, the usual one first.
private struct OpenWithMenu: View {
    var store: FileBrowserStore
    var item: RemoteFile

    var body: some View {
        let apps = Self.apps(for: item)
        if !apps.isEmpty {
            Menu("Open With", systemImage: "square.grid.2x2") {
                ForEach(Array(apps.enumerated()), id: \.element) { index, app in
                    Button { store.openInApp([item], with: app) } label: {
                        Image(nsImage: Self.icon(app))
                        Text(FileManager.default.displayName(atPath: app.path) + (index == 0 ? " (default)" : ""))
                    }
                    if index == 0, apps.count > 1 { Divider() }
                }
            }
        }
    }

    private static func apps(for item: RemoteFile) -> [URL] {
        guard let type = item.contentType else { return [] }
        let usual = NSWorkspace.shared.urlForApplication(toOpen: type)
        var names: Set<String> = []
        let others = NSWorkspace.shared.urlsForApplications(toOpen: type).filter { $0 != usual }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        // Several copies of one app are listed once.
        return ([usual].compactMap { $0 } + others).filter { names.insert($0.lastPathComponent).inserted }
    }

    private static func icon(_ app: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
}
