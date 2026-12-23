import Foundation

/// Deterministic fixture scenarios for UI tests and screenshots. Only
/// available in DEBUG builds and only when requested by launch argument.
enum FixtureMode: String, Sendable, CaseIterable {
    case standard
    case offline
    case warnings
    case transfers
    case limitedPermissions
}

/// Debug-only presentation overrides used to verify appearance and
/// accessibility variants without changing system settings.
struct DebugOverrides: Sendable, Equatable {
    enum Appearance: String, Sendable { case light, dark, contrastLight, contrastDark }

    var appearance: Appearance?
    var reduceTransparency = false
    var reduceMotion = false
    var initialSection: String?
    var startAtOnboarding = false
    var showSheet: String?
    var initialPath: String?
    var initialSelection: String?
    /// DEBUG screenshots: open a torrent window for this task, on this tab.
    var torrentWindow: String?
    var torrentTab: String?
    /// DEBUG screenshots: extra Files tabs to open, comma-separated paths.
    var fileTabs: [String] = []
    /// DEBUG screenshots: walk onboarding to "certificate",
    /// "verificationError", or "summary" with the fixture accounts.
    var onboardingStep: String?

    static let none = DebugOverrides()
}

/// The dependency container for one app process.
struct AppEnvironment: Sendable {
    let vault: SecretVault
    let repository: ProfileRepository
    let history: TransferHistoryRepository
    let bookmarks: SecurityScopedBookmarkStore
    let router: ConnectionRouter
    let connectionService: ConnectionService
    let dataDirectory: URL
    let fixtureMode: FixtureMode?
    let overrides: DebugOverrides
    #if DEBUG
    let fixtureNAS: FixtureNAS?
    #endif

    var isFixture: Bool { fixtureMode != nil }

    /// True when this process is hosting unit tests; the app then stays inert
    /// (no reconnect, no Keychain access) so tests control everything.
    static var isHostingUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// The live environment used for every ordinary launch.
    static func live() -> AppEnvironment {
        let directory = ProfileRepository.applicationSupportDirectory()
        let router = ConnectionRouter(direct: DirectConnectionResolver(),
                                      quickConnect: QuickConnectConnectionResolver(resolver: QuickConnectResolver()))
        #if DEBUG
        return AppEnvironment(vault: KeychainVault(), repository: ProfileRepository(directory: directory),
                              history: TransferHistoryRepository(directory: directory),
                              bookmarks: SecurityScopedBookmarkStore(directory: directory), router: router,
                              connectionService: ConnectionService(router: router, transports: LiveTransportFactory()),
                              dataDirectory: directory, fixtureMode: nil, overrides: .none, fixtureNAS: nil)
        #else
        return AppEnvironment(vault: KeychainVault(), repository: ProfileRepository(directory: directory),
                              history: TransferHistoryRepository(directory: directory),
                              bookmarks: SecurityScopedBookmarkStore(directory: directory), router: router,
                              connectionService: ConnectionService(router: router, transports: LiveTransportFactory()),
                              dataDirectory: directory, fixtureMode: nil, overrides: .none)
        #endif
    }

    /// Chooses the environment from launch arguments. In Release builds this
    /// always returns the live environment: fixture mode cannot be activated.
    static func resolve(arguments: [String] = ProcessInfo.processInfo.arguments) -> AppEnvironment {
        #if DEBUG
        if isHostingUnitTests {
            var inert = fixture(mode: .standard)
            inert = AppEnvironment(vault: inert.vault, repository: inert.repository, history: inert.history, bookmarks: inert.bookmarks,
                                   router: inert.router, connectionService: inert.connectionService, dataDirectory: inert.dataDirectory,
                                   fixtureMode: nil, overrides: DebugOverrides(startAtOnboarding: true), fixtureNAS: inert.fixtureNAS)
            return inert
        }
        let defaults = UserDefaults.standard
        var overrides = DebugOverrides()
        if let appearance = defaults.string(forKey: "NASGuyAppearance") { overrides.appearance = DebugOverrides.Appearance(rawValue: appearance) }
        overrides.reduceTransparency = defaults.bool(forKey: "NASGuyReduceTransparency")
        overrides.reduceMotion = defaults.bool(forKey: "NASGuyReduceMotion")
        overrides.initialSection = defaults.string(forKey: "NASGuySection")
        overrides.startAtOnboarding = defaults.bool(forKey: "NASGuyFixtureOnboarding")
        overrides.showSheet = defaults.string(forKey: "NASGuyShowSheet")
        overrides.initialPath = defaults.string(forKey: "NASGuyPath")
        overrides.initialSelection = defaults.string(forKey: "NASGuySelect")
        overrides.torrentWindow = defaults.string(forKey: "NASGuyTorrent")
        overrides.torrentTab = defaults.string(forKey: "NASGuyTorrentTab")
        overrides.fileTabs = defaults.string(forKey: "NASGuyTabs")?.split(separator: ",").map(String.init) ?? []
        overrides.onboardingStep = defaults.string(forKey: "NASGuyOnboardingStep")
        // Only honor the fixture flag when it was passed on the command line
        // for this launch, never from persisted defaults.
        guard let index = arguments.firstIndex(of: "-NASGuyFixtureMode"), arguments.indices.contains(index + 1),
              let mode = FixtureMode(rawValue: arguments[index + 1]) else {
            var live = AppEnvironment.live()
            live = AppEnvironment(vault: live.vault, repository: live.repository, history: live.history, bookmarks: live.bookmarks,
                                  router: live.router, connectionService: live.connectionService, dataDirectory: live.dataDirectory,
                                  fixtureMode: nil, overrides: overrides, fixtureNAS: nil)
            return live
        }
        return fixture(mode: mode, overrides: overrides)
        #else
        return live()
        #endif
    }

    #if DEBUG
    /// A fully isolated fixture environment: temporary data folder, in-memory
    /// vault, deterministic transport. Never touches the user's saved
    /// connections or Keychain.
    static func fixture(mode: FixtureMode, overrides: DebugOverrides = .none) -> AppEnvironment {
        let directory = FileManager.default.temporaryDirectory.appending(path: "NASGuyFixture-\(mode.rawValue)-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let latency = UserDefaults.standard.string(forKey: "NASGuyFixtureLatencyMS").flatMap(Int.init) ?? 35
        let nas = FixtureNAS(mode: mode, latency: .milliseconds(latency))
        let router = ConnectionRouter(direct: DirectConnectionResolver(),
                                      quickConnect: QuickConnectConnectionResolver(resolver: FixtureQuickConnectResolver()))
        return AppEnvironment(vault: InMemoryVault(), repository: ProfileRepository(directory: directory),
                              history: TransferHistoryRepository(directory: directory),
                              bookmarks: SecurityScopedBookmarkStore(directory: nil), router: router,
                              connectionService: ConnectionService(router: router, transports: FixtureTransportFactory(nas: nas)),
                              dataDirectory: directory, fixtureMode: mode, overrides: overrides, fixtureNAS: nas)
    }
    #endif
}
