import AppKit
import SwiftUI

/// Finder's icon view, with previews for pictures and movies.
struct FileIconView: View {
    @Bindable var store: FileBrowserStore
    var items: [RemoteFile]
    var isSearchResult: Bool
    @AppStorage("files.iconSize") private var iconSize = 64.0

    var body: some View {
        // Reading these here redraws the icons when they change.
        FileIcons(store: store, items: items, isSearchResult: isSearchResult, iconSize: iconSize, version: store.listVersion,
                  selection: store.selection, renamingID: store.renamingID, clipboard: store.clipboard,
                  quickLookItem: store.quickLookItem, quickLookURL: store.quickLookURL)
    }
}

private struct FileIcons: NSViewRepresentable {
    var store: FileBrowserStore
    var items: [RemoteFile]
    var isSearchResult: Bool
    var iconSize: CGFloat
    var version: Int
    var selection: Set<RemoteFile.ID>
    var renamingID: RemoteFile.ID?
    var clipboard: FileClipboard?
    var quickLookItem: RemoteFile?
    var quickLookURL: URL?

    func makeCoordinator() -> FileIconController { FileIconController(store: store) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let collection = context.coordinator.collection
        scrollView.documentView = collection
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        Task { if !NSApp.isTypingInTextField { collection.window?.makeFirstResponder(collection) } }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(items: items, isSearch: isSearchResult, iconSize: iconSize)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: FileIconController) { coordinator.stop() }
}
