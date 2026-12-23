import MaclovingOnboarding
import MaclovingKit
import SwiftUI

/// NAS Guy — Your NAS. Handled.
///
/// An independent native management client for Synology NAS devices. Not
/// affiliated with or endorsed by Synology Inc.
@main
struct NASGuyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: AppStore
    /// Updates from macloving.app (Sparkle) and Report a Problem. NAS Guy is free.
    @StateObject private var macloving = Macloving(appSlug: "nasguy")

    init() {
        let store = AppStore(environment: AppEnvironment.resolve())
        _store = State(initialValue: store)
    }

    var body: some Scene {
        WindowGroup("NAS Guy", id: MainWindow.id) {
            RootView()
                .nasGuyColors()
                .environment(store)
                .onAppear { appDelegate.store = store }
        }
        .defaultSize(width: Metrics.windowSize.width, height: Metrics.windowSize.height)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            // About NAS Guy (the shared Macloving About window), Check for Updates…,
            // Get Beta Updates, Report a Problem…
            MaclovingCommands(macloving: macloving)
            // Help › Welcome to NAS Guy
            MaclovingOnboardingCommand(pages: WelcomePages.pages)
            AppCommands(store: store)
        }

        // One window per torrent: every file, tracker and peer, and its own settings.
        WindowGroup("Torrent", id: "torrent", for: String.self) { $taskID in
            if let taskID {
                TorrentWindow(taskID: taskID)
                    .nasGuyColors()
                    .environment(store)
            }
        }
        // Opened from a task, so no "New Torrent Window" in the File menu.
        .commandsRemoved()
        .defaultSize(width: 900, height: 660)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)

        Settings {
            SettingsView()
                .nasGuyColors()
                .environment(store)
        }
    }
}
