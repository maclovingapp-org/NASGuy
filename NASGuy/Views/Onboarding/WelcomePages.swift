import MaclovingOnboarding
import SwiftUI

/// NAS Guy's first-run welcome, built from the shared Macloving template. It
/// says what the app does and how it treats your NAS, then hands over to the
/// connection screen in the main window, which is where setup happens.
enum WelcomePages {
    /// Bump when the pages change enough to show them again.
    static let version = 1

    @OnboardingBuilder
    static func pages() -> [OnboardingPage] {
        OnboardingPage.welcome(
            title: "Welcome to NAS Guy",
            message: "Manage your Synology NAS from your Mac, without opening DSM in a browser.",
            items: [
                OnboardingItem(symbol: "folder", title: "Files",
                               detail: "Browse, upload, download and share what’s on your NAS."),
                OnboardingItem(symbol: "arrow.down.circle", title: "Downloads",
                               detail: "Add links and torrents to Download Station and watch them finish."),
                OnboardingItem(symbol: "gauge.with.dots.needle.33percent", title: "System",
                               detail: "See free space, disk health, CPU and memory at a glance."),
            ]
        )
        OnboardingPage.features(
            id: "privacy",
            title: "Your NAS stays yours",
            symbol: OnboardingSymbol("lock.shield"),
            items: [
                OnboardingItem(symbol: "network", title: "Direct connection",
                               detail: "NAS Guy talks only to your NAS, by its address, a DDNS name or QuickConnect."),
                OnboardingItem(symbol: "key", title: "Passwords in your Keychain",
                               detail: "Nothing about your account leaves this Mac."),
                OnboardingItem(symbol: "hand.raised", title: "No accounts, no analytics",
                               detail: "An independent app, not affiliated with or endorsed by Synology Inc."),
            ]
        )
        OnboardingPage.done(
            title: "What you’ll need",
            items: [
                OnboardingItem(symbol: "externaldrive.connected.to.line.below", title: "Your NAS’s address",
                               detail: "The one you use for DSM, a DDNS name, or a QuickConnect ID."),
                OnboardingItem(symbol: "person.crop.circle", title: "Your DSM account",
                               detail: "Two-factor codes work. You can add more NAS later from the sidebar."),
            ],
            finishTitle: "Connect a NAS"
        )
    }

    /// Shows the pages once, on a first run.
    @MainActor
    static func showIfNeeded() {
        MaclovingOnboarding.showIfNeeded(version: version, pages: pages)
    }

    #if DEBUG
    /// `-NASGuyOnboardingSnapshots` writes every page, light and dark, to the
    /// app's temporary folder for the owner's review, then quits.
    @MainActor
    static func writeSnapshotsIfRequested() {
        guard UserDefaults.standard.bool(forKey: "NASGuyOnboardingSnapshots") else { return }
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("onboarding")
        let files = (try? MaclovingOnboarding.writeSnapshots(to: directory, pages: pages)) ?? []
        print("onboarding snapshots: \(files.count) in \(directory.path)")
        exit(0)
    }
    #endif
}
