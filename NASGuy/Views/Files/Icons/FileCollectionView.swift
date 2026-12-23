import AppKit
import QuickLookUI

/// Finder's icon view keys, clicks and menus on top of `NSCollectionView`.
final class FileCollectionView: NSCollectionView, NSMenuItemValidation, FileCommandActions {
    weak var controller: FileIconController?
    var quickLook: QuickLookPanelController?
    private var renameTask: Task<Void, Never>?

    // MARK: Clicks

    override func mouseDown(with event: NSEvent) {
        renameTask?.cancel()
        guard let controller, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return super.mouseDown(with: event) }
        if event.clickCount == 2 {
            controller.openItem(at: path, inNewTab: event.modifierFlags.contains(.command))
            return
        }
        let wasOnlySelection = selectionIndexPaths == [path] && window?.firstResponder === self
            && event.modifierFlags.isDisjoint(with: [.command, .shift, .option, .control])
        super.mouseDown(with: event)
        guard wasOnlySelection, event.clickCount == 1, controller.isName(at: path, event: event) else { return }
        // A second, slower click on a selected name edits it.
        renameTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
            guard !Task.isCancelled, self?.selectionIndexPaths == [path] else { return }
            self?.controller?.store.beginRename()
        }
    }

    func cancelPendingRename() { renameTask?.cancel() }

    override func menu(for event: NSEvent) -> NSMenu? {
        renameTask?.cancel()
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else {
            controller?.select([])
            return controller?.contextMenu(for: [])
        }
        if !selectionIndexPaths.contains(path) { controller?.select([path.item]) }
        return controller?.contextMenu(for: controller?.store.selection ?? [])
    }

    /// Pinching changes the icon size.
    override func magnify(with event: NSEvent) { controller?.scaleIcons(by: 1 + event.magnification) }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        renameTask?.cancel()
        guard let controller, !controller.store.handleKey(event) else { return }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        if modifiers.isEmpty, let key = event.specialKey, [.leftArrow, .rightArrow, .upArrow, .downArrow].contains(key) {
            controller.move(key, extending: event.modifierFlags.contains(.shift))
        } else if modifiers.isEmpty, let characters = event.characters, controller.typeSelect(characters) {
            return
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: Edit menu

    @objc func copy(_ sender: Any?) { controller?.store.copySelection(cut: false) }
    @objc func cut(_ sender: Any?) { controller?.store.copySelection(cut: true) }
    @objc func delete(_ sender: Any?) { controller?.store.requestDelete() }
    @objc func paste(_ sender: Any?) { controller?.store.pasteFromPasteboard() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { controller?.store.canPerform(item.action) ?? false }

    // MARK: Focus and Quick Look

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        controller?.cancelSpring()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        super.draggingEnded(sender)
        controller?.cancelSpring()
    }

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { controller?.store.quickLookItem != nil }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { quickLook?.begin(.shared()) }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { quickLook?.end(.shared()) }
    }
}
