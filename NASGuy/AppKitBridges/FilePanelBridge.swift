import AppKit
import UniformTypeIdentifiers

/// Thin async wrappers over `NSOpenPanel` / `NSSavePanel`. Panels grant the
/// sandboxed app access to exactly what the user picks.
@MainActor
enum FilePanelBridge {
    private static func present(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            return await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            }
        }
        return await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
    }

    /// Picks a local folder (e.g. a download destination).
    static func chooseFolder(title: String, prompt: String, startingAt directory: URL? = nil) async -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.message = title
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let directory { panel.directoryURL = directory }
        return await present(panel) == .OK ? panel.url : nil
    }

    /// Picks files and/or folders to upload.
    static func chooseItemsForUpload(destinationName: String) async -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "Upload to “\(destinationName)”"
        panel.message = "Choose files or folders to upload to “\(destinationName)”."
        panel.prompt = "Upload"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        return await present(panel) == .OK ? panel.urls : []
    }

    /// Saves text to a user-chosen location (diagnostics export).
    static func save(text: String, suggestedName: String) async -> Bool {
        let panel = NSSavePanel()
        panel.title = "Export Diagnostics"
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard await present(panel) == .OK, let url = panel.url else { return false }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

extension UTType {
    /// BitTorrent metainfo files.
    static let torrent = UTType(filenameExtension: "torrent", conformingTo: .data) ?? .data
}
