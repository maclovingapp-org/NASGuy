import AppKit
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import os

extension UTType {
    /// Items dragged within NAS Guy (paths on the connected NAS).
    static let nasGuyRemoteItem = UTType(exportedAs: "com.macloving.nasguy.remote-item")
}

/// A file or folder being dragged. Inside NAS Guy it carries the NAS path, so
/// dropping it on a folder moves (or, with Option, copies) it on the NAS.
/// Dropped in Finder, it's downloaded there: a file as itself, a folder with
/// everything in it.
struct RemoteDragItem: Codable, Transferable, Hashable, Sendable {
    var path: String
    var name: String
    var isDirectory: Bool
    var connectionID: UUID

    init(_ file: RemoteFile, connectionID: UUID) {
        path = file.path
        name = file.name
        isDirectory = file.isDirectory
        self.connectionID = connectionID
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .nasGuyRemoteItem)
        FileRepresentation(exportedContentType: .data) { item in
            SentTransferredFile(try await RemoteDragExporter.export(item))
        }
    }
}

/// Downloads dragged items for Finder into a temporary folder. The browser
/// store registers its connection's File Station service here.
enum RemoteDragExporter {
    struct Source: Sendable {
        var connectionID: UUID
        var files: FileStationService
    }

    private static let source = OSAllocatedUnfairLock<Source?>(initialState: nil)

    static func register(_ value: Source?) { source.withLock { $0 = value } }

    struct Unavailable: LocalizedError {
        var errorDescription: String? { "NAS Guy is no longer connected to that NAS." }
    }

    static func export(_ item: RemoteDragItem) async throws -> URL {
        guard let current = source.withLock({ $0 }), current.connectionID == item.connectionID else { throw Unavailable() }
        let staging = FileManager.default.temporaryDirectory
            .appending(path: "NASGuy Drags", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            return try await download(item, into: staging, files: current.files)
        } catch {
            // Don't keep half of a large folder where nobody sees it.
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    private static func download(_ item: RemoteDragItem, into staging: URL, files: FileStationService) async throws -> URL {
        let name = FilenameSanitizer.sanitize(item.name)
        guard item.isDirectory else {
            let target = try FilenameSanitizer.destination(for: name, in: staging)
            _ = try await files.download(path: item.path, into: target, progress: { _, _ in })
            return target
        }
        let root = try FilenameSanitizer.destination(components: [name], in: staging, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let layout = FolderLayout(entries: try await files.enumerate(folder: item.path), remoteRoot: item.path, root: root)
        guard layout.skipped == 0 else { throw DSMError.unsafeRemotePath }
        for entry in layout.items {
            try FileManager.default.createDirectory(at: entry.remote.isDirectory ? entry.local : entry.local.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            if !entry.remote.isDirectory { _ = try await files.download(path: entry.remote.path, into: entry.local, progress: { _, _ in }) }
        }
        return root
    }
}

/// Accepts NAS items (move, or copy with Option) and Finder files (upload) on
/// a folder: a folder in the list or grid, a shared folder in the sidebar, or
/// a crumb in the path bar.
struct FolderDropDelegate: DropDelegate {
    var folderPath: String
    var store: FileBrowserStore
    @Binding var isTargeted: Bool
    /// Opens the folder when a drag is held over it, as in Finder.
    var spring: SpringLoad?

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.nasGuyRemoteItem]) || (info.hasItemsConforming(to: [.fileURL]) && store.canUploadInto(folderPath))
    }

    func dropEntered(info: DropInfo) {
        isTargeted = validateDrop(info: info)
        spring?.start()
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
        spring?.cancel()
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return DropProposal(operation: .forbidden) }
        if info.hasItemsConforming(to: [.nasGuyRemoteItem]) {
            return DropProposal(operation: NSEvent.modifierFlags.contains(.option) ? .copy : .move)
        }
        return DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        spring?.cancel()
        let copy = NSEvent.modifierFlags.contains(.option)
        let remote = info.itemProviders(for: [.nasGuyRemoteItem])
        if !remote.isEmpty {
            Task { @MainActor in
                var paths: [String] = []
                for provider in remote {
                    if let item = await provider.load(RemoteDragItem.self) { paths.append(item.path) }
                }
                store.dropItems(paths: paths, into: folderPath, copy: copy)
            }
            return true
        }
        let local = info.itemProviders(for: [.fileURL])
        guard !local.isEmpty, store.canUploadInto(folderPath) else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in local {
                if let url = await provider.load(URL.self) { urls.append(url) }
            }
            if !urls.isEmpty { store.upload(urls, into: folderPath) }
        }
        return true
    }
}

/// Waits a moment before a held drag opens what's under it.
@MainActor
final class SpringLoad {
    var action: () -> Void = {}
    private var task: Task<Void, Never>?

    func start() {
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { action() }
        }
    }

    func cancel() { task?.cancel() }
}

private struct FolderDropTarget: ViewModifier {
    var folderPath: String?
    var store: FileBrowserStore
    var cornerRadius: CGFloat
    var onSpring: (() -> Void)?
    @State private var isTargeted = false
    @State private var spring = SpringLoad()

    func body(content: Content) -> some View {
        if let folderPath {
            content
                .onDrop(of: [.nasGuyRemoteItem, .fileURL], delegate: FolderDropDelegate(folderPath: folderPath, store: store, isTargeted: $isTargeted, spring: spring))
                .onAppear { spring.action = onSpring ?? { store.navigate(to: folderPath) } }
                .onDisappear { spring.cancel() }
                .overlay {
                    if isTargeted {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Instrument.accent, lineWidth: 2)
                            .background(Palette.wash(Instrument.accent), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                            .allowsHitTesting(false)
                    }
                }
        } else {
            content
        }
    }
}

extension View {
    /// Makes a folder accept dragged NAS items and Finder files.
    func folderDropTarget(_ folderPath: String?, store: FileBrowserStore, cornerRadius: CGFloat = Instrument.rowRadius,
                          onSpring: (() -> Void)? = nil) -> some View {
        modifier(FolderDropTarget(folderPath: folderPath, store: store, cornerRadius: cornerRadius, onSpring: onSpring))
    }
}

extension NSItemProvider {
    /// The provider's value as `T`, or nil when it has none.
    @MainActor func load<T: Transferable & Sendable>(_ type: T.Type) async -> T? {
        await withCheckedContinuation { continuation in
            _ = loadTransferable(type: type) { result in continuation.resume(returning: try? result.get()) }
        }
    }
}
