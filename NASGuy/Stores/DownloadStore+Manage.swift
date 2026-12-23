import AppKit

/// Changing tasks beyond pause, resume and remove, and the station's settings.
extension DownloadStore {
    var canChangeSettings: Bool { canAdd && connection.capabilities.isAdministrator }

    /// Tasks whose folder can still change: those that aren't done.
    var movableTasks: [DownloadTask] { selectedTasks.filter { $0.status != .finished && $0.status != .seeding } }
    var canChangeDestination: Bool { canDelete && !movableTasks.isEmpty && connection.capabilities.files.isAvailable }

    var linkedTasks: [DownloadTask] { selectedTasks.filter { $0.uri?.contains(":") == true } }

    func copyLinks() {
        let links = linkedTasks.compactMap(\.uri)
        guard !links.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(links.joined(separator: "\n"), forType: .string)
    }

    func changeDestination(to path: String) {
        isChoosingDestination = false
        let ids = movableTasks.map(\.id)
        Task {
            do {
                let result = try await connection.downloads.setDestination(path, ids: ids)
                if !result.failedIDs.isEmpty {
                    app?.post(Banner(style: .warning, title: "\(result.failedIDs.count) task\(result.failedIDs.count == 1 ? "" : "s") couldn’t be moved"))
                }
            } catch {
                app?.report(error.asDSMError, context: "changing a download’s folder")
            }
            refresh()
        }
    }

    func loadSettings() async {
        guard isAvailable else { return }
        if let settings = try? await connection.downloads.serverSettings() { serverSettings = settings }
    }

    /// Returns what went wrong, or nil.
    func saveSettings(_ settings: DownloadServerSettings) async -> ErrorPresentation? {
        do {
            try await connection.downloads.save(settings, replacing: serverSettings ?? DownloadServerSettings())
            serverSettings = settings
            if !settings.defaultDestination.isEmpty { defaultDestination = settings.defaultDestination }
            return nil
        } catch {
            return error.asDSMError.presentation
        }
    }

    /// Opens Add Download with dropped torrent files or links filled in.
    func acceptDrop(_ urls: [URL]) -> Bool {
        guard canAdd else { return false }
        if let file = urls.first(where: \.isFileURL) {
            guard file.pathExtension.lowercased() == "torrent" else { return false }
            droppedTorrent = file
        } else {
            droppedLinks = urls.map(\.absoluteString).joined(separator: "\n")
        }
        isAddingDownload = true
        return !urls.isEmpty
    }
}
