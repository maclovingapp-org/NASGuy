import AppKit

/// Items moved into one folder, kept so the move can be undone.
struct FileMove: Equatable {
    var paths: [String]
    var destination: String

    /// The moves that put everything back where it was.
    var inverse: [FileMove] {
        Dictionary(grouping: paths, by: RemotePath.parent(of:))
            .map { parent, paths in
                FileMove(paths: paths.map { RemotePath.join(destination, RemotePath.lastComponent($0)) }, destination: parent)
            }
            .sorted { $0.destination < $1.destination }
    }
}

/// What Finder offers on files beyond opening, copying and moving them:
/// duplicates, archives, folder sizes, favorites, Go to Folder and Undo.
extension FileBrowserStore {
    // MARK: Undo

    func registerMoveUndo(_ moves: [FileMove]) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { store in
            let back = moves.flatMap(\.inverse)
            for move in back {
                store.startCopyMove(paths: move.paths, destination: move.destination, move: true, overwrite: nil, registersUndo: false)
            }
            // Registered while undoing, so this is Redo (and the other way round).
            store.registerMoveUndo(back)
        }
        undoManager.setActionName("Move")
    }

    func registerRenameUndo(path: String, oldName: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { store in
            store.rename(path, to: oldName, registersUndo: false)
            store.registerRenameUndo(path: RemotePath.join(RemotePath.parent(of: path), oldName), oldName: RemotePath.lastComponent(path))
        }
        undoManager.setActionName("Rename")
    }

    /// Undoing New Folder removes the folder, but only while it's still empty.
    func registerNewFolderUndo(_ path: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { store in
            Task {
                guard let page = try? await store.files.list(folder: path, offset: 0, limit: 1, sort: FileSort()), page.total == 0, page.items.isEmpty else {
                    store.app?.post(Banner(style: .info, title: "“\(RemotePath.lastComponent(path))” isn’t empty, so it was kept"))
                    return
                }
                store.confirmDelete(DeleteRequest(paths: [path], names: [RemotePath.lastComponent(path)], nasName: store.connection.profile.displayName))
            }
        }
        undoManager.setActionName("New Folder")
    }

    // MARK: Duplicate

    var canDuplicate: Bool { canModifySelection && !isSearchActive }

    func duplicateSelection() {
        guard canDuplicate else { return }
        duplicate(paths: selectedItems.map(\.path))
    }

    /// The name a duplicate gets: "Plan copy.pdf", then "Plan copy 2.pdf".
    nonisolated static func copyName(for name: String, isDirectory: Bool, taken: Set<String>) -> String {
        let ext = isDirectory ? "" : (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        var candidate = "\(base) copy\(suffix)"
        var number = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(base) copy \(number)\(suffix)"
            number += 1
        }
        return candidate
    }

    /// File Station can't copy an item beside itself, so each one is copied into
    /// a temporary folder, renamed there, and moved back next to the original.
    func duplicate(paths: [String]) {
        for (parent, group) in Dictionary(grouping: paths, by: RemotePath.parent(of:)) where parent != RemotePath.root {
            perform(.duplicate, paths: group, destination: parent) { [weak self] id in
                guard let self else { return }
                let files = self.files
                let entries = try await files.allItems(in: parent, sort: FileSort(), foldersFirst: false)
                var taken = Set(entries.map { $0.name.lowercased() })
                let directories = Set(entries.filter(\.isDirectory).map(\.path))
                let staging = try await files.createFolder(in: parent, name: ".nasguy-duplicate-\(UUID().uuidString.prefix(8))").path
                do {
                    let copy = try await files.startCopyMove(paths: group, destination: staging, move: false, overwrite: nil)
                    try await self.waitForTask(id, status: { try await files.copyMoveStatus(taskID: copy) }, stop: { await files.stopCopyMove(taskID: copy) })
                    var made: [String] = []
                    for path in group {
                        let name = RemotePath.lastComponent(path)
                        let newName = Self.copyName(for: name, isDirectory: directories.contains(path), taken: taken)
                        taken.insert(newName.lowercased())
                        _ = try await files.rename(path: RemotePath.join(staging, name), to: newName)
                        made.append(RemotePath.join(staging, newName))
                    }
                    let move = try await files.startCopyMove(paths: made, destination: parent, move: true, overwrite: false)
                    try await self.waitForTask(id, status: { try await files.copyMoveStatus(taskID: move) }, stop: { await files.stopCopyMove(taskID: move) })
                    if made.count == 1 { self.pendingSelectionPath = RemotePath.join(parent, RemotePath.lastComponent(made[0])) }
                } catch {
                    // Only copies are in there. Not cancelled along with this task.
                    Task { _ = try? await files.startDelete(paths: [staging]) }
                    throw error
                }
                // Gone before the folder is listed again.
                if let task = try? await files.startDelete(paths: [staging]) {
                    try? await self.waitForTask(id, status: { try await files.deleteStatus(taskID: task) }, stop: {})
                }
            }
        }
    }

    // MARK: Archives

    private func supports(_ api: String) -> Bool { connection.capabilities.negotiatedVersions[api] != nil }

    var canCompress: Bool { canDuplicate && supports(FileStationService.API.compress) }
    var canExtract: Bool { canDuplicate && selectedItems.allSatisfy(canExtract) }

    func canExtract(_ item: RemoteFile) -> Bool {
        item.isArchive && isLinkUsable && !isSearchActive && supports(FileStationService.API.extract)
    }

    func compressSelection() {
        guard canCompress else { return }
        let targets = selectedItems
        guard let first = targets.first else { return }
        let parent = first.parentPath
        let siblings = parent == currentPath ? items : (childItems[parent] ?? [])
        // "Plans.zip" for one item, "Archive.zip" for several, numbered if taken.
        let base = targets.count == 1 ? (first.isDirectory ? first.name : (first.name as NSString).deletingPathExtension) : "Archive"
        let name = FilenameSanitizer.uniqueName("\(base).zip", existing: Set(siblings.map(\.name)))
        let archive = RemotePath.join(parent, name)
        let paths = targets.map(\.path)
        perform(.compress, paths: paths, destination: parent) { [weak self] id in
            guard let self else { return }
            let files = self.files
            let task = try await files.startCompress(paths: paths, archive: archive)
            try await self.wait(for: task, api: FileStationService.API.compress, id: id)
            self.pendingSelectionPath = archive
        }
    }

    func extractSelection() {
        guard canExtract else { return }
        selectedItems.forEach(extract)
    }

    func extract(_ item: RemoteFile) {
        perform(.extract, paths: [item.path], destination: item.parentPath) { [weak self] id in
            guard let self else { return }
            let task = try await self.files.startExtract(archive: item.path, destination: item.parentPath)
            try await self.wait(for: task, api: FileStationService.API.extract, id: id)
        }
    }

    // MARK: Opening in an app

    /// Fetches files and opens them in their app, or in `application`. The copy
    /// is locked, because changes made to it wouldn't reach the NAS.
    func openInApp(_ documents: [RemoteFile], with application: URL? = nil) {
        guard !documents.isEmpty, isLinkUsable else { return }
        let files = self.files
        let opener = self.opener
        perform(.open, paths: documents.map(\.path), destination: nil) { [weak self] id in
            var urls: [URL] = []
            for (index, item) in documents.enumerated() {
                let url = try await LocalCopies.document(item) { target in
                    _ = try await files.download(path: item.path, into: target) { done, total in
                        guard let total, total > 0 else { return }
                        let fraction = (Double(index) + Double(done) / Double(total)) / Double(documents.count)
                        Task { @MainActor in self?.showProgress(fraction, of: id) }
                    }
                }
                urls.append(url)
            }
            try Task.checkCancellation()
            do {
                try await opener(urls, application)
            } catch {
                self?.app?.post(Banner(style: .warning, title: "No app could open “\(documents[0].name)”",
                                       message: "Choose one with Open With, or download the file."))
            }
        }
    }

    private func wait(for task: String, api: String, id: UUID) async throws {
        let files = self.files
        try await waitForTask(id, status: { try await files.taskStatus(api, taskID: task) }, stop: { await files.stopTask(api, taskID: task) })
    }

    // MARK: New folder with the selection

    func newFolderWithSelection() {
        guard canDuplicate, let parent = selectedItems.first?.parentPath else { return }
        let paths = selectedItems.map(\.path)
        let siblings = parent == currentPath ? items : (childItems[parent] ?? [])
        let name = FilenameSanitizer.uniqueName("New Folder With Items", existing: Set(siblings.map(\.name)))
        Task {
            do {
                let folder = try await files.createFolder(in: parent, name: name)
                pendingSelectionPath = folder.path
                startCopyMove(paths: paths, destination: folder.path, move: true, overwrite: nil)
            } catch {
                app?.report(error.asDSMError, context: "creating a folder")
            }
        }
    }

    // MARK: Folder size

    var canMeasureFolders: Bool { supports(FileStationService.API.dirSize) }

    func measureFolder(_ path: String) async {
        do {
            folderSizes[path] = try await files.folderSize(path)
        } catch {
            let mapped = error.asDSMError
            if !mapped.isCancellation { app?.report(mapped, context: "adding up a folder") }
        }
    }

    // MARK: Favorites

    func addFavorites(_ paths: [String]) {
        for path in paths where !favorites.contains(path) && path != RemotePath.root { favorites.append(path) }
    }

    func removeFavorite(_ path: String) { favorites.removeAll { $0 == path } }

    // MARK: Go to Folder

    /// Opens a typed path: a folder opens, a file is shown in its folder.
    /// Returns what went wrong, or nil.
    func goTo(path typed: String) async -> String? {
        var path = typed.trimmingCharacters(in: .whitespaces)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if !path.hasPrefix("/") { path = isAtRoot ? "/" + path : RemotePath.join(currentPath, path) }
        if path == RemotePath.root { navigate(to: path); return nil }
        if sharePaths.contains(path) { navigate(to: path); return nil }
        do {
            guard let item = try await files.info(paths: [path]).first else { return "There’s nothing at that path." }
            if item.isDirectory { navigate(to: item.path) } else { reveal(item) }
            return nil
        } catch {
            return error.asDSMError.presentation.message
        }
    }

    // MARK: Clipboard and drops

    /// Cut items are drawn faded until they're pasted.
    func isCut(_ item: RemoteFile) -> Bool { clipboard?.isCut == true && clipboard?.paths.contains(item.path) == true }

    /// Files copied in Finder, ready to be uploaded with Paste.
    var canPasteFiles: Bool { canUpload && NSPasteboard.general.availableType(from: [.fileURL]) != nil }

    /// Paste: files copied in Finder are uploaded, items copied here are copied (or moved).
    func pasteFromPasteboard() {
        let urls = NSPasteboard.general.fileURLs
        if urls.isEmpty { paste() } else if canUpload { upload(urls) }
    }

    /// Whether dropping these items on a folder would change anything.
    func canDrop(_ paths: [String], into folder: String, copy: Bool) -> Bool {
        guard isLinkUsable, folder != RemotePath.root else { return false }
        return paths.contains { path in
            path != folder && !RemotePath.isWithin(folder, ancestor: path) && (copy || RemotePath.parent(of: path) != folder)
        }
    }

    func copyPathnames() {
        let paths = selection.isEmpty ? [currentPath] : selectedItems.map(\.path)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    /// Free space on the volume of the folder being shown.
    var freeBytes: Int64? {
        if let share = RemotePath.shareName(of: currentPath), let free = shareFreeBytes["/" + share] { return free }
        return nil
    }
}

extension RemoteFile {
    /// Archives File Station can extract.
    var isArchive: Bool { !isDirectory && ["zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "xz", "iso"].contains(fileExtension) }
}
