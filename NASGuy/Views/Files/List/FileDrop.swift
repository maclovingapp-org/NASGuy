import AppKit

/// What a drop on a folder does: NAS items move there (or are copied with
/// Option), and Finder files are uploaded.
@MainActor
enum FileDrop {
    static func operation(pasteboard: NSPasteboard, folder: String, copies: Bool, store: FileBrowserStore) -> NSDragOperation {
        let remote = pasteboard.remoteItems
        if !remote.isEmpty {
            guard store.canDrop(remote.map(\.path), into: folder, copy: copies) else { return [] }
            return copies ? .copy : .move
        }
        return pasteboard.availableType(from: [.fileURL]) != nil && store.canUploadInto(folder) ? .copy : []
    }

    static func perform(pasteboard: NSPasteboard, folder: String, copies: Bool, store: FileBrowserStore) -> Bool {
        let remote = pasteboard.remoteItems
        if !remote.isEmpty {
            store.dropItems(paths: remote.map(\.path), into: folder, copy: copies)
            return true
        }
        let urls = pasteboard.fileURLs
        guard !urls.isEmpty, store.canUploadInto(folder) else { return false }
        store.upload(urls, into: folder)
        return true
    }
}
