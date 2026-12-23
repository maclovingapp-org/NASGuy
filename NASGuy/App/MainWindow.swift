import AppKit
import SwiftUI

/// The app's one main window. Its scene is a `WindowGroup` (so closing it
/// doesn't quit the app), and `openWindow(id:)` on a group always makes another
/// window, so callers go through here to reuse the one that exists.
@MainActor
enum MainWindow {
    static let id = "main"

    static var current: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(id) == true && $0.canBecomeMain }
    }

    /// Brings the main window forward, opening it only if it was closed.
    static func show(using openWindow: OpenWindowAction) {
        if let window = current {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: id)
        }
    }
}
