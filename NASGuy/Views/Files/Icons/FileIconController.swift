import AppKit
import SwiftUI

/// Drives the icon view: items, selection, renaming in place, and drag and drop.
@MainActor
final class FileIconController: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, NSTextFieldDelegate {
    let store: FileBrowserStore
    let collection = FileCollectionView()
    let layout = FileIconLayout()
    private(set) var items: [RemoteFile] = []
    private var shown: (path: String, version: Int, isSearch: Bool)?
    private var shownCut: Set<String> = []
    private var iconSize: CGFloat = 64
    private var editedID: RemoteFile.ID?
    private var pendingOffset: CGFloat?
    /// Where ⇧-arrow selections start, and the item the arrows move from.
    private var anchor: Int?
    private var lead: Int?
    private var typed = TypeSelectBuffer()
    private var spring: (path: String, task: Task<Void, Never>)?
    private var keyObservers: [NSObjectProtocol] = []

    init(store: FileBrowserStore) {
        self.store = store
        super.init()
        collection.controller = self
        collection.collectionViewLayout = layout
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.allowsEmptySelection = true
        collection.backgroundColors = [.clear]
        collection.register(FileIconItem.self, forItemWithIdentifier: FileIconItem.identifier)
        collection.registerForDraggedTypes([.nasGuyRemoteItem, .fileURL])
        collection.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        collection.setDraggingSourceOperationMask(.copy, forLocal: false)
        collection.dataSource = self
        collection.delegate = self
        collection.setAccessibilityIdentifier("file-grid")
        collection.setAccessibilityLabel("Files")
        collection.quickLook = QuickLookPanelController(store: store, view: collection) { [weak self] in self?.iconFrame(of: $0) }
        // Selected names turn gray when the window isn't in front.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            keyObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.collection.visibleItems().forEach { $0.view.needsDisplay = true } }
            })
        }
    }

    func stop() {
        keyObservers.forEach(NotificationCenter.default.removeObserver)
        keyObservers = []
        cancelSpring()
        collection.cancelPendingRename()
        // The view doesn't keep its data source alive, and one more layout
        // pass without it would ask for items nobody can make.
        collection.removeFromSuperview()
    }

    // MARK: Updating

    func update(items new: [RemoteFile], isSearch: Bool, iconSize: CGFloat) {
        let size = FileIconCellView.size(iconSize: iconSize, showsLocation: isSearch)
        let resized = iconSize != self.iconSize
        self.iconSize = iconSize
        layout.cellSize = size
        let cut = store.clipboard?.isCut == true ? Set(store.clipboard?.paths ?? []) : []
        let isNewPlace = shown?.path != store.currentPath || shown?.isSearch != isSearch
        if isNewPlace || shown?.version != store.listVersion || cut != shownCut || resized, editedID == nil {
            if isNewPlace {
                if let shown, !shown.isSearch, !items.isEmpty { store.scrollOffsets[shown.path] = collection.visibleRect.minY }
                pendingOffset = isSearch ? 0 : store.scrollOffsets[store.currentPath] ?? 0
                (anchor, lead) = (nil, nil)
            }
            shown = (store.currentPath, store.listVersion, isSearch)
            shownCut = cut
            show(new, animated: !isNewPlace)
        }
        if let offset = pendingOffset, !items.isEmpty {
            pendingOffset = nil
            collection.layoutSubtreeIfNeeded()
            collection.scroll(NSPoint(x: 0, y: offset))
        }
        showSelection()
        collection.quickLook?.update()
        if let id = store.renamingID, id != editedID { beginEditing(id) }
    }

    /// Fades items in and out where the folder changed and slides the others along.
    private func show(_ new: [RemoteFile], animated: Bool) {
        let difference = new.map(\.id).difference(from: items.map(\.id))
        let wasEmpty = items.isEmpty
        items = new
        if !difference.isEmpty {
            (anchor, lead) = (nil, nil)
            if animated, !wasEmpty, difference.count <= 200, collection.window != nil {
                var removed: Set<IndexPath> = [], inserted: Set<IndexPath> = []
                for change in difference {
                    switch change {
                    case .remove(let offset, _, _): removed.insert(IndexPath(item: offset, section: 0))
                    case .insert(let offset, _, _): inserted.insert(IndexPath(item: offset, section: 0))
                    }
                }
                let target = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? collection : collection.animator()
                target.performBatchUpdates {
                    collection.deleteItems(at: removed)
                    collection.insertItems(at: inserted)
                }
            } else {
                collection.reloadData()
            }
        }
        for case let item as FileIconItem in collection.visibleItems() {
            if let index = collection.indexPath(for: item)?.item, items.indices.contains(index) { fill(item, with: items[index]) }
        }
    }

    private func fill(_ item: FileIconItem, with file: RemoteFile) {
        item.show(file, iconSize: iconSize, location: shown?.isSearch == true ? file.parentPath : nil, isCut: shownCut.contains(file.path), store: store)
    }

    private func showSelection() {
        let wanted = Set(items.indices.filter { store.selection.contains(items[$0].id) }.map { IndexPath(item: $0, section: 0) })
        guard wanted != collection.selectionIndexPaths else { return }
        collection.selectionIndexPaths = wanted
        if wanted.count == 1, let only = wanted.first {
            (anchor, lead) = (only.item, only.item)
            reveal(only.item)
        }
    }

    private func reveal(_ index: Int) {
        collection.layoutSubtreeIfNeeded()
        collection.scrollToVisible(layout.frame(at: index).insetBy(dx: 0, dy: -8))
    }

    // MARK: Items

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: FileIconItem.identifier, for: indexPath)
        guard let item = item as? FileIconItem, items.indices.contains(indexPath.item) else { return item }
        fill(item, with: items[indexPath.item])
        if indexPath.item == items.count - 1, store.paging.hasMore, shown?.isSearch != true { Task { self.store.loadMore() } }
        return item
    }

    // MARK: Selection

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        if collectionView.selectionIndexPaths.count == 1 { anchor = indexPaths.first?.item }
        lead = indexPaths.first?.item
        reportSelection()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { reportSelection() }

    private func reportSelection() {
        let ids = Set(collection.selectionIndexPaths.compactMap { items.indices.contains($0.item) ? items[$0.item].id : nil })
        if ids != store.selection { store.selection = ids }
    }

    func select(_ indexes: Set<Int>) {
        collection.selectionIndexPaths = Set(indexes.map { IndexPath(item: $0, section: 0) })
        reportSelection()
    }

    /// Arrow keys: along a row, or to the item above or below.
    func move(_ key: NSEvent.SpecialKey, extending: Bool) {
        guard !items.isEmpty else { return }
        guard let from = lead ?? collection.selectionIndexPaths.map(\.item).min() else {
            (anchor, lead) = (0, 0)
            select([0])
            reveal(0)
            return
        }
        let step = switch key {
        case .leftArrow: -1
        case .rightArrow: 1
        case .upArrow: -layout.columns
        default: layout.columns
        }
        var target = from + step
        // Down from above a short last row goes to the last item; past either end stays put.
        if key == .downArrow, target >= items.count, from / layout.columns < (items.count - 1) / layout.columns { target = items.count - 1 }
        guard items.indices.contains(target) else { return }
        lead = target
        if extending {
            let start = anchor ?? from
            anchor = start
            select(Set(min(start, target)...max(start, target)))
        } else {
            anchor = target
            select([target])
        }
        reveal(target)
    }

    func typeSelect(_ characters: String) -> Bool {
        guard typed.accepts(characters) else { return false }
        let text = typed.append(characters)
        guard let index = TypeSelectBuffer.match(text, in: items.enumerated().map { ($0.offset, $0.element.name) }) else { return true }
        (anchor, lead) = (index, index)
        select([index])
        reveal(index)
        return true
    }

    func openItem(at path: IndexPath, inNewTab: Bool) {
        guard items.indices.contains(path.item) else { return }
        let file = items[path.item]
        if inNewTab, file.isDirectory { store.openTab(file.path); return }
        store.open(store.selection.contains(file.id) ? store.selectedItems : [file])
    }

    func contextMenu(for ids: Set<RemoteFile.ID>) -> NSMenu {
        NSHostingMenu(rootView: FileContextMenu(store: store, ids: ids, isSearchResult: shown?.isSearch == true))
    }

    static let iconSizes = 40.0...160.0

    func scaleIcons(by factor: CGFloat) {
        UserDefaults.standard.set(min(max(iconSize * factor, Self.iconSizes.lowerBound), Self.iconSizes.upperBound), forKey: "files.iconSize")
    }

    // MARK: Renaming in place

    private func item(for id: RemoteFile.ID) -> FileIconItem? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return collection.item(at: index) as? FileIconItem
    }

    private func iconFrame(of id: RemoteFile.ID) -> NSRect? { item(for: id).map { $0.cell.convert($0.cell.iconFrame, to: collection) } }

    func isName(at path: IndexPath, event: NSEvent) -> Bool {
        guard store.canRename, shown?.isSearch != true, let cell = (collection.item(at: path) as? FileIconItem)?.cell else { return false }
        return cell.nameFrame.insetBy(dx: -4, dy: -2).contains(cell.convert(event.locationInWindow, from: nil))
    }

    private func beginEditing(_ id: RemoteFile.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        reveal(index)
        // After this update, once the item is on screen.
        Task {
            guard self.editedID == nil, self.store.renamingID == id, let item = self.item(for: id) else { return }
            self.editedID = id
            item.cell.field.delegate = self
            item.cell.beginEditing()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        finishEditing()
        store.cancelRename()
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard editedID != nil, let field = notification.object as? NSTextField else { return }
        let name = field.stringValue
        finishEditing()
        store.renameText = name
        store.commitRename()
    }

    private func finishEditing() {
        let cell = editedID.flatMap(item(for:))?.cell
        editedID = nil
        shown?.version = -1
        cell?.endEditing()
        if collection.window?.firstResponder is NSText { collection.window?.makeFirstResponder(collection) }
    }

    // MARK: Drag and drop

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        items.indices.contains(indexPath.item) ? RemoteFilePromise(file: items[indexPath.item], connectionID: store.connection.profile.id) : nil
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        collection.cancelPendingRename()
    }

    /// The folder under the pointer, or the one being shown.
    private func dropFolder(at index: Int, on operation: NSCollectionView.DropOperation) -> RemoteFile? {
        operation == .on && items.indices.contains(index) && items[index].isDirectory ? items[index] : nil
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop info: any NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        // Between items means beside a folder, unless the pointer is right on one.
        if let path = collectionView.indexPathForItem(at: collectionView.convert(info.draggingLocation, from: nil)) {
            proposedIndexPath.pointee = path as NSIndexPath
            dropOperation.pointee = .on
        }
        let folder = dropFolder(at: proposedIndexPath.pointee.item, on: dropOperation.pointee)
        if folder == nil { dropOperation.pointee = .before }
        if folder == nil, shown?.isSearch == true { cancelSpring(); return [] }
        let operation = FileDrop.operation(pasteboard: info.draggingPasteboard, folder: folder?.path ?? store.currentPath,
                                           copies: info.draggingSourceOperationMask == .copy, store: store)
        if let folder, operation != [] { startSpring(folder.path) } else { cancelSpring() }
        return operation
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop info: any NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        cancelSpring()
        return FileDrop.perform(pasteboard: info.draggingPasteboard, folder: dropFolder(at: indexPath.item, on: dropOperation)?.path ?? store.currentPath,
                                copies: info.draggingSourceOperationMask == .copy, store: store)
    }

    /// A drag held over a folder opens it.
    private func startSpring(_ path: String) {
        guard spring?.path != path else { return }
        cancelSpring()
        spring = (path, Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.store.navigate(to: path)
        })
    }

    func cancelSpring() {
        spring?.task.cancel()
        spring = nil
    }
}
