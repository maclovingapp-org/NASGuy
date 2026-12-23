import AppKit
import SwiftUI

/// Finder's list view: folders open in place, columns sort, resize, reorder and
/// hide, and items rename and drag directly.
struct FileListView: View {
    @Bindable var store: FileBrowserStore
    var items: [RemoteFile]
    var isSearchResult: Bool

    var body: some View {
        // Reading these here redraws the list when they change.
        FileOutline(store: store, items: isSearchResult ? items.sorted(by: store.sort) : items, isSearchResult: isSearchResult,
                    version: store.listVersion, selection: store.selection, renamingID: store.renamingID,
                    clipboard: store.clipboard, sort: store.sort,
                    quickLookItem: store.quickLookItem, quickLookURL: store.quickLookURL)
    }
}

private struct FileOutline: NSViewRepresentable {
    var store: FileBrowserStore
    var items: [RemoteFile]
    var isSearchResult: Bool
    var version: Int
    var selection: Set<RemoteFile.ID>
    var renamingID: RemoteFile.ID?
    var clipboard: FileClipboard?
    var sort: FileSort
    var quickLookItem: RemoteFile?
    var quickLookURL: URL?

    func makeCoordinator() -> FileListController { FileListController(store: store) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.documentView = context.coordinator.outline
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        let outline = context.coordinator.outline
        Task { if !NSApp.isTypingInTextField { outline.window?.makeFirstResponder(outline) } }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(items: items, isSearch: isSearchResult)
    }
}

extension [RemoteFile] {
    /// Search results arrive by name; other orders are sorted here.
    func sorted(by sort: FileSort) -> [RemoteFile] {
        func ordered(_ a: RemoteFile, _ b: RemoteFile) -> ComparisonResult {
            switch sort.field {
            case .name: a.name.localizedStandardCompare(b.name)
            case .size: compare(a.isDirectory ? -1 : a.size ?? -1, b.isDirectory ? -1 : b.size ?? -1)
            case .kind: a.kind.localizedStandardCompare(b.kind)
            case .modified: compare(a.modified ?? .distantPast, b.modified ?? .distantPast)
            case .created: compare(a.created ?? .distantPast, b.created ?? .distantPast)
            case .owner: (a.owner ?? "").localizedStandardCompare(b.owner ?? "")
            }
        }
        func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult { a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame }
        let wanted: ComparisonResult = sort.ascending ? .orderedAscending : .orderedDescending
        return sorted { a, b in
            let result = ordered(a, b)
            return result == .orderedSame ? a.name.localizedStandardCompare(b.name) == .orderedAscending : result == wanted
        }
    }
}
