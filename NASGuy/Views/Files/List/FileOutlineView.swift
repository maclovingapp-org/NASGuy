import AppKit
import QuickLookUI

/// Finder's list view keys and menus on top of `NSOutlineView`.
final class FileOutlineView: NSOutlineView, NSMenuItemValidation, FileCommandActions {
    weak var browser: FileBrowserStore?
    var quickLook: QuickLookPanelController?
    /// Builds the right-click menu for the clicked items (none for empty space).
    var contextMenuProvider: ((Set<RemoteFile.ID>) -> NSMenu)?
    var isSearchResult = false

    func node(atRow row: Int) -> FileNode? { row >= 0 ? item(atRow: row) as? FileNode : nil }

    override func keyDown(with event: NSEvent) {
        if browser?.handleKey(event) != true { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard let node = node(atRow: row) else {
            deselectAll(nil)
            return contextMenuProvider?([])
        }
        // A right-click on the selection acts on all of it; elsewhere it selects that item.
        if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        _ = node
        return contextMenuProvider?(Set(selectedRowIndexes.compactMap { self.node(atRow: $0)?.file.id }))
    }

    /// Dragging an icon or a name (or anything selected) drags the items; a drag
    /// that starts in the empty part of a row selects the rows it passes.
    override func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
        let row = row(at: mouseDownPoint)
        if selectedRowIndexes.contains(row) { return true }
        guard column(at: mouseDownPoint) == column(withIdentifier: FileColumn.name.identifier),
              let cell = view(atColumn: column(at: mouseDownPoint), row: row, makeIfNecessary: false) as? FileNameCellView else { return false }
        return cell.contentRect.contains(cell.convert(mouseDownPoint, from: self))
    }

    // MARK: Edit menu

    @objc func copy(_ sender: Any?) { browser?.copySelection(cut: false) }
    @objc func cut(_ sender: Any?) { browser?.copySelection(cut: true) }
    @objc func delete(_ sender: Any?) { browser?.requestDelete() }
    @objc func paste(_ sender: Any?) { browser?.pasteFromPasteboard() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { browser?.canPerform(item.action) ?? false }

    // MARK: Quick Look

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { browser?.quickLookItem != nil }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { quickLook?.begin(.shared()) }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { quickLook?.end(.shared()) }
    }
}
