import AppKit
import SwiftUI

/// Drives the list view: rows, selection, sorting, columns, renaming in place,
/// and drag and drop.
@MainActor
final class FileListController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    let store: FileBrowserStore
    let outline = FileOutlineView()
    private(set) var roots: [FileNode] = []
    private var nodes: [String: FileNode] = [:]
    private var shown: (path: String, version: Int, isSearch: Bool)?
    private var shownCut: Set<String> = []
    private var shownSort: FileSort?
    private var needsReload = false
    private var pendingOffset: CGFloat?
    /// True while the list is changed from here, so it isn't reported back as the user's doing.
    private var isUpdating = false
    private var editedID: RemoteFile.ID?

    init(store: FileBrowserStore) {
        self.store = store
        super.init()
        setUp()
    }

    private func setUp() {
        outline.browser = store
        outline.style = .inset
        outline.rowHeight = 24
        outline.rowSizeStyle = .custom
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = true
        outline.allowsColumnReordering = true
        outline.allowsColumnResizing = true
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.autoresizesOutlineColumn = false
        outline.indentationPerLevel = 16
        // The container shows through; a fill of its own picks up the desktop's tint in dark mode.
        outline.backgroundColor = .clear
        for column in FileColumn.allCases {
            let tableColumn = NSTableColumn(identifier: column.identifier)
            tableColumn.title = column.title
            tableColumn.minWidth = column.width.minimum
            tableColumn.width = column.width.ideal
            tableColumn.isHidden = column.isHiddenByDefault
            if column == .size { tableColumn.headerCell.alignment = .right }
            if column.sortField != nil {
                tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: [.name, .kind, .owner].contains(column))
            }
            outline.addTableColumn(tableColumn)
            if column == .name { outline.outlineTableColumn = tableColumn }
        }
        // Sample data never changes the layout kept for real use.
        if store.app?.environment.isFixture == true {
            fillsNameColumn = true
        } else {
            fillsNameColumn = UserDefaults.standard.object(forKey: "NSTableView Columns \(Self.autosaveName)") == nil
            outline.autosaveName = Self.autosaveName
            outline.autosaveTableColumns = true
        }
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(openClickedRow)
        outline.registerForDraggedTypes([.nasGuyRemoteItem, .fileURL])
        outline.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.setAccessibilityIdentifier("file-table")
        outline.setAccessibilityLabel("Files")
        let headerMenu = NSMenu()
        headerMenu.delegate = self
        outline.headerView?.menu = headerMenu
        outline.quickLook = QuickLookPanelController(store: store, view: outline) { [weak self] in self?.iconFrame(of: $0) }
        outline.contextMenuProvider = { [weak self] ids in self?.contextMenu(for: ids) ?? NSMenu() }
    }

    private func iconFrame(of id: RemoteFile.ID) -> NSRect? {
        guard let row = nodes[id].map({ outline.row(forItem: $0) }), row >= 0,
              let cell = outline.view(atColumn: outline.column(withIdentifier: FileColumn.name.identifier), row: row, makeIfNecessary: false) as? FileNameCellView
        else { return nil }
        return cell.convert(cell.icon.frame, to: outline)
    }

    private static let autosaveName = "files.columns"
    /// Until the list has a saved layout, the name takes the room the other columns leave.
    private var fillsNameColumn = false

    private func fillNameColumnIfNeeded() {
        guard fillsNameColumn, let width = outline.enclosingScrollView?.contentSize.width, width > 0,
              let name = outline.tableColumn(withIdentifier: FileColumn.name.identifier) else { return }
        fillsNameColumn = false
        outline.sizeToFit()
        let excess = outline.frame.width - width
        if excess > 0 { name.width = max(name.minWidth, name.width - excess) }
    }

    // MARK: Updating

    func update(items: [RemoteFile], isSearch: Bool) {
        let cut = store.clipboard?.isCut == true ? Set(store.clipboard?.paths ?? []) : []
        isUpdating = true
        defer { isUpdating = false }
        if fillsNameColumn { Task { fillNameColumnIfNeeded() } }
        if needsReload || shown?.path != store.currentPath || shown?.version != store.listVersion || shown?.isSearch != isSearch || cut != shownCut {
            let isNewPlace = shown?.path != store.currentPath || shown?.isSearch != isSearch
            if isNewPlace { leavePlace(for: isSearch) }
            let canAnimate = !needsReload && !isNewPlace && !isSearch && cut == shownCut && shownSort == store.sort
            shown = (store.currentPath, store.listVersion, isSearch)
            shownCut = cut
            shownSort = store.sort
            outline.isSearchResult = isSearch
            setHidden(!isSearch, column: .location)
            let previous = nodes
            let before = Snapshot(roots: roots, nodes: nodes)
            nodes = [:]
            roots = items.map { makeNode($0, previous: previous, expands: !isSearch) }
            if isRenaming {
                needsReload = true
            } else {
                needsReload = false
                if !canAnimate || !showChanges(since: before) { outline.reloadData() }
                if !isSearch { roots.forEach(expandIfNeeded) }
            }
        }
        returnToOffset()
        let descriptor = FileColumn.allCases.first { $0.sortField == store.sort.field }
            .map { NSSortDescriptor(key: $0.rawValue, ascending: store.sort.ascending) }
        if let descriptor, outline.sortDescriptors.first != descriptor { outline.sortDescriptors = [descriptor] }
        showSelection()
        outline.quickLook?.update()
        if let id = store.renamingID, id != editedID { beginEditing(id) }
    }

    // MARK: Changes in place

    /// What the list showed before an update.
    private struct Snapshot {
        var roots: [FileNode]
        var children: [ObjectIdentifier: [FileNode]]
        var files: [ObjectIdentifier: RemoteFile]

        init(roots: [FileNode], nodes: [String: FileNode]) {
            self.roots = roots
            children = [:]
            files = [:]
            for node in nodes.values {
                files[ObjectIdentifier(node)] = node.file
                if !node.children.isEmpty { children[ObjectIdentifier(node)] = node.children }
            }
        }
    }

    /// Slides rows in and out where the folder changed, leaving the rest of the
    /// list alone. False when there's too much to show that way.
    private func showChanges(since before: Snapshot) -> Bool {
        var changes: [(parent: FileNode?, removed: IndexSet, inserted: IndexSet)] = []
        var changed: [FileNode] = []
        func compare(_ parent: FileNode?, _ old: [FileNode], _ new: [FileNode]) {
            let difference = new.difference(from: old, by: ===)
            if !difference.isEmpty {
                var removed = IndexSet(), inserted = IndexSet()
                for change in difference {
                    switch change {
                    case .remove(let offset, _, _): removed.insert(offset)
                    case .insert(let offset, _, _): inserted.insert(offset)
                    }
                }
                changes.append((parent, removed, inserted))
            }
            for node in new {
                let id = ObjectIdentifier(node)
                guard let file = before.files[id] else { continue }
                if file != node.file { changed.append(node) }
                if outline.isItemExpanded(node) { compare(node, before.children[id] ?? [], node.children) }
            }
        }
        // A first listing just appears.
        guard !before.roots.isEmpty else { return false }
        compare(nil, before.roots, roots)
        guard changes.reduce(changed.count, { $0 + $1.removed.count + $1.inserted.count }) <= 200 else { return false }
        let effect: NSTableView.AnimationOptions = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? [] : [.effectFade, .slideUp]
        outline.beginUpdates()
        for change in changes {
            outline.removeItems(at: change.removed, inParent: change.parent, withAnimation: effect)
            outline.insertItems(at: change.inserted, inParent: change.parent, withAnimation: effect)
        }
        outline.endUpdates()
        for node in changed { outline.reloadItem(node) }
        return true
    }

    // MARK: Scroll position

    /// Remembers where the folder being left was scrolled to.
    private func leavePlace(for isSearch: Bool) {
        if let shown, !shown.isSearch, !roots.isEmpty { store.scrollOffsets[shown.path] = outline.visibleRect.minY }
        pendingOffset = isSearch ? 0 : store.scrollOffsets[store.currentPath] ?? 0
    }

    /// Scrolls a folder to where it was last time, once its rows are here.
    private func returnToOffset() {
        guard let offset = pendingOffset, outline.numberOfRows > 0 else { return }
        pendingOffset = nil
        outline.scroll(NSPoint(x: outline.visibleRect.minX, y: offset > 0 ? offset : -(outline.headerView?.frame.height ?? 0)))
    }

    private func makeNode(_ file: RemoteFile, previous: [String: FileNode], expands: Bool) -> FileNode {
        let node = previous[file.path] ?? FileNode(file: file)
        node.file = file
        nodes[file.path] = node
        node.children = expands && store.expandedPaths.contains(file.path)
            ? (store.childItems[file.path] ?? []).map { makeNode($0, previous: previous, expands: true) } : []
        return node
    }

    private func expandIfNeeded(_ node: FileNode) {
        let expanded = node.file.isDirectory && store.expandedPaths.contains(node.file.path)
        if expanded {
            if !outline.isItemExpanded(node) { outline.expandItem(node) }
            node.children.forEach(expandIfNeeded)
        } else if outline.isItemExpanded(node) {
            outline.collapseItem(node)
        }
    }

    private func showSelection() {
        let rows = IndexSet(store.selection.compactMap { id in nodes[id].map { outline.row(forItem: $0) } }.filter { $0 >= 0 })
        guard rows != outline.selectedRowIndexes, !isRenaming else { return }
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        // Selected from elsewhere (a new folder, going up): bring it into view.
        if rows.count == 1, let row = rows.first, pendingOffset == nil { outline.scrollRowToVisible(row) }
    }

    // MARK: Rows

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil ? roots.count : (item as? FileNode)?.children.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? FileNode)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? FileNode)?.file.isDirectory == true && shown?.isSearch != true
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode, let column = tableColumn.flatMap({ FileColumn(rawValue: $0.identifier.rawValue) }) else { return nil }
        let reused = outlineView.makeView(withIdentifier: column.identifier, owner: nil) as? FileTextCellView
        let cell = reused ?? (column == .name ? FileNameCellView() : FileTextCellView(column: column))
        cell.label.stringValue = column.text(for: node.file, width: tableColumn?.width ?? .infinity)
        cell.label.toolTip = column == .name || column == .location ? cell.label.stringValue : nil
        cell.alphaValue = shownCut.contains(node.file.path) ? 0.5 : 1
        if let nameCell = cell as? FileNameCellView {
            nameCell.icon.image = SystemFileIcon.image(for: node.file)
            nameCell.label.delegate = self
            if node.file.id != editedID { nameCell.fitEditor(nil) }
            // A second click on a selected name edits it, as in Finder.
            nameCell.label.isEditable = !node.file.isShare && store.isLinkUsable && shown?.isSearch != true
            nameCell.label.onBeginEditing = { [weak self] in self?.editingBegan(in: $0) }
        }
        // More of a long folder as its end comes into view.
        if node === roots.last, store.paging.hasMore, shown?.isSearch != true {
            Task { self.store.loadMore() }
        }
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        tableColumn?.identifier == FileColumn.name.identifier ? (item as? FileNode)?.file.name : nil
    }

    /// Dates gain or lose their time as their column is resized.
    func outlineViewColumnDidResize(_ notification: Notification) {
        guard let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn, let old = notification.userInfo?["NSOldWidth"] as? CGFloat,
              [.modified, .created].contains(FileColumn(rawValue: column.identifier.rawValue)),
              (old < FileColumn.fullDateWidth) != (column.width < FileColumn.fullDateWidth) else { return }
        let index = outline.column(withIdentifier: column.identifier)
        outline.reloadData(forRowIndexes: IndexSet(integersIn: 0..<outline.numberOfRows), columnIndexes: [index])
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating else { return }
        let ids = Set(outline.selectedRowIndexes.compactMap { outline.node(atRow: $0)?.file.id })
        if ids != store.selection { store.selection = ids }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isUpdating, let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        store.expand(node.file.path)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isUpdating, let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        store.collapse(node.file.path)
    }

    @objc private func openClickedRow() {
        guard let node = outline.node(atRow: outline.clickedRow) else { return }
        if node.file.isDirectory, NSEvent.modifierFlags.contains(.command) { store.openTab(node.file.path); return }
        // Double-clicking one of several selected items opens them all.
        store.open(store.selection.contains(node.file.id) ? store.selectedItems : [node.file])
    }

    // MARK: Sorting and columns

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !isUpdating, let descriptor = outlineView.sortDescriptors.first,
              let field = descriptor.key.flatMap(FileColumn.init)?.sortField else { return }
        store.sort = FileSort(field: field, ascending: descriptor.ascending)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for column in FileColumn.allCases where column != .name && column != .location {
            let item = NSMenuItem(title: column.title, action: #selector(toggleColumn), keyEquivalent: "")
            item.target = self
            item.representedObject = column.rawValue
            item.state = outline.tableColumn(withIdentifier: column.identifier)?.isHidden == false ? .on : .off
            menu.addItem(item)
        }
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let column = (sender.representedObject as? String).flatMap(FileColumn.init) else { return }
        setHidden(sender.state == .on, column: column)
    }

    private func setHidden(_ isHidden: Bool, column: FileColumn) {
        guard let tableColumn = outline.tableColumn(withIdentifier: column.identifier), tableColumn.isHidden != isHidden else { return }
        tableColumn.isHidden = isHidden
    }

    private func contextMenu(for ids: Set<RemoteFile.ID>) -> NSMenu {
        NSHostingMenu(rootView: FileContextMenu(store: store, ids: ids, isSearchResult: outline.isSearchResult))
    }

    // MARK: Renaming in place

    private var isRenaming: Bool { editedID != nil }

    private func beginEditing(_ id: RemoteFile.ID) {
        guard let node = nodes[id] else { return }
        let row = outline.row(forItem: node)
        let column = outline.column(withIdentifier: FileColumn.name.identifier)
        guard row >= 0, column >= 0 else { return }
        outline.scrollRowToVisible(row)
        guard let cell = outline.view(atColumn: column, row: row, makeIfNecessary: true) as? FileNameCellView else { return }
        cell.label.isEditable = true
        // After this update, once the row is on screen.
        Task { self.outline.window?.makeFirstResponder(cell.label) }
    }

    /// Called when a name starts being edited, however that happened.
    private func editingBegan(in field: NSTextField) {
        guard let node = outline.node(atRow: outline.row(for: field)) else { return }
        editedID = node.file.id
        (field.superview as? FileNameCellView)?.fitEditor(node.file.name)
        if store.renamingID != node.file.id {
            store.renameText = node.file.name
            store.renamingID = node.file.id
        }
        // The name without its extension is selected, ready to be replaced.
        let name = node.file.name as NSString
        let length = node.file.isDirectory || name.pathExtension.isEmpty ? name.length : (name.deletingPathExtension as NSString).length
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: length)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        if let field = control as? NSTextField, let id = editedID { field.stringValue = nodes[id]?.file.name ?? field.stringValue }
        store.cancelRename()
        editedID = nil
        (control.superview as? FileNameCellView)?.fitEditor(nil)
        needsReload = true
        outline.window?.makeFirstResponder(outline)
        return true
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, editedID != nil else { return }
        (field.superview as? FileNameCellView)?.fitEditor(field.currentEditor()?.string ?? field.stringValue)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, editedID != nil else { return }
        editedID = nil
        (field.superview as? FileNameCellView)?.fitEditor(nil)
        store.renameText = field.stringValue
        // Leaves the row as typed until the new name is shown.
        needsReload = true
        store.commitRename()
        if outline.window?.firstResponder is NSText { outline.window?.makeFirstResponder(outline) }
    }

    // MARK: Drag and drop

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let node = item as? FileNode else { return nil }
        return RemoteFilePromise(file: node.file, connectionID: store.connection.profile.id)
    }

    /// The folder a drop would go into: the folder under the pointer, or the one being shown.
    private func dropFolder(for item: Any?) -> (node: FileNode?, path: String) {
        var node = item as? FileNode
        while let current = node, !current.file.isDirectory { node = outline.parent(forItem: current) as? FileNode }
        return (node, node?.file.path ?? store.currentPath)
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        let target = dropFolder(for: item)
        if target.node == nil, outline.isSearchResult { return [] }
        let operation = FileDrop.operation(pasteboard: info.draggingPasteboard, folder: target.path, copies: wantsCopy(info), store: store)
        if operation != [] { outlineView.setDropItem(target.node, dropChildIndex: NSOutlineViewDropOnItemIndex) }
        return operation
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        FileDrop.perform(pasteboard: info.draggingPasteboard, folder: dropFolder(for: item).path, copies: wantsCopy(info), store: store)
    }

    private func wantsCopy(_ info: any NSDraggingInfo) -> Bool { info.draggingSourceOperationMask == .copy }
}
