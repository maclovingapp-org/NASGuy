import AppKit
import UniformTypeIdentifiers

extension NSPasteboard.PasteboardType {
    static let nasGuyRemoteItem = NSPasteboard.PasteboardType(UTType.nasGuyRemoteItem.identifier)
}

/// One dragged file. Inside NAS Guy it's the item's path on the NAS; in Finder
/// it's a promise, kept by downloading the file to where it was dropped.
final class RemoteFilePromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    private let item: RemoteDragItem

    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(file: RemoteFile, connectionID: UUID) {
        item = RemoteDragItem(file, connectionID: connectionID)
        super.init()
        fileType = (file.isDirectory ? UTType.folder : file.contentType ?? .data).identifier
        delegate = self
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.nasGuyRemoteItem] + super.writableTypes(for: pasteboard)
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == .nasGuyRemoteItem ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .nasGuyRemoteItem ? try? JSONEncoder().encode(item) : super.pasteboardPropertyList(forType: type)
    }

    // MARK: NSFilePromiseProviderDelegate

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        FilenameSanitizer.sanitize(item.name)
    }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Self.queue }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL) async throws {
        let local = try await RemoteDragExporter.export(item)
        defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        try FileManager.default.moveItem(at: local, to: url)
    }
}

extension NSPasteboard {
    /// The NAS paths being dragged, when the drag came from NAS Guy.
    var remoteItems: [RemoteDragItem] {
        (pasteboardItems ?? []).compactMap { item in
            item.data(forType: .nasGuyRemoteItem).flatMap { try? JSONDecoder().decode(RemoteDragItem.self, from: $0) }
        }
    }

    var fileURLs: [URL] {
        (readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
}
