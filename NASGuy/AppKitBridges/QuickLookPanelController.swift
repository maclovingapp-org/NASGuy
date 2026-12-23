import AppKit
import QuickLookUI

/// The system Quick Look panel for NAS files. It stays open while the arrow
/// keys move through the files behind it, and zooms from the item's icon.
@MainActor
final class QuickLookPanelController: NSObject, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    private let store: FileBrowserStore
    private weak var view: NSView?
    /// The icon's place in `view`, where the panel opens from and closes to.
    private let iconFrame: (RemoteFile.ID) -> NSRect?
    private var item: PreviewItem?

    init(store: FileBrowserStore, view: NSView, iconFrame: @escaping (RemoteFile.ID) -> NSRect?) {
        self.store = store
        self.view = view
        self.iconFrame = iconFrame
    }

    /// Opens, updates or closes the panel to match the store.
    func update() {
        guard let file = store.quickLookItem else {
            item = nil
            if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible, panel.dataSource === self { panel.orderOut(nil) }
            return
        }
        guard let view, let window = view.window, window.isVisible, item?.file.id != file.id || item?.url != store.quickLookURL else { return }
        item = PreviewItem(file: file, url: store.quickLookURL)
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible, panel.dataSource === self {
            panel.reloadData()
        } else {
            // The panel asks the first responder's chain who controls it.
            if !view.containsFirstResponder { window.makeFirstResponder(view) }
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func begin(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
    }

    func end(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
        panel.delegate = nil
        item = nil
        store.closeQuickLook()
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { item == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { item }

    /// Arrow keys move the selection behind the panel.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown, let view,
              [.upArrow, .downArrow, .leftArrow, .rightArrow].contains(event.specialKey) else { return false }
        view.keyDown(with: event)
        return true
    }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        guard let view, let window = view.window, let file = (item as? PreviewItem)?.file, let frame = iconFrame(file.id),
              view.visibleRect.intersects(frame) else { return .zero }
        return window.convertToScreen(view.convert(frame, to: nil))
    }

    func previewPanel(_ panel: QLPreviewPanel!, transitionImageFor item: (any QLPreviewItem)!, contentRect: UnsafeMutablePointer<NSRect>!) -> Any! {
        (item as? PreviewItem).map { SystemFileIcon.image(for: $0.file) }
    }
}

/// While its file is still being fetched the URL is nil, and the panel says it's loading.
private final class PreviewItem: NSObject, QLPreviewItem {
    let file: RemoteFile
    let url: URL?

    init(file: RemoteFile, url: URL?) {
        self.file = file
        self.url = url
    }

    var previewItemURL: URL! { url }
    var previewItemTitle: String! { file.name }
}

extension NSView {
    var containsFirstResponder: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder === self || responder.isDescendant(of: self)
    }
}
