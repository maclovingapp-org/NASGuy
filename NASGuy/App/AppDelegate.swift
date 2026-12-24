import AppKit

/// App lifecycle hooks SwiftUI doesn't cover: staying open when the window
/// closes, confirming quit while transfers run, and logging out DSM sessions
/// before the process exits.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var store: AppStore?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        Log.app.info("NAS Guy launched")
    }

    /// Closing the window keeps NAS Guy running and signed in, like Mail or
    /// Finder: transfers carry on, and the Dock icon or Window › NAS Guy (⌘0)
    /// brings the window back. Only Quit (⌘Q) signs out of DSM.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.transfers.saveHistory()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        if store.transfers.hasActivity, !store.quitConfirmed {
            // Ask in the window, with NAS Guy's own dialog; reopen the window
            // if it was closed. Answering Quit calls terminate again.
            if store.openMainWindow != nil || MainWindow.current != nil {
                if let window = MainWindow.current { window.makeKeyAndOrderFront(nil) } else { store.openMainWindow?() }
                NSApp.activate()
                store.isConfirmingQuit = true
                return .terminateCancel
            }
            let alert = NSAlert()
            alert.messageText = "Quit while transfers are in progress?"
            alert.informativeText = "\(store.transfers.summary.capitalized). Quitting cancels them, and partially downloaded files are removed."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Continue Transfers")
            alert.addButton(withTitle: "Quit")
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
            store.transfers.cancelAll()
        }
        guard let connection = store.connection else { return .terminateNow }
        // Log out of DSM, but never hold up quitting for more than a moment.
        Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await connection.close() }
                group.addTask { try? await Task.sleep(for: .milliseconds(1500)) }
                await group.next()
                group.cancelAll()
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
