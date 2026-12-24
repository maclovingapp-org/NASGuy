import AppKit
import Foundation
import Observation

enum AppSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case files
    case downloads
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .files: "Files"
        case .downloads: "Downloads"
        case .system: "System"
        }
    }

    var symbol: String {
        switch self {
        case .files: "folder"
        case .downloads: "arrow.down.circle"
        case .system: "gauge.with.dots.needle.33percent"
        }
    }
}

/// A non-modal message about an operational problem or result.
struct Banner: Identifiable, Equatable {
    enum Style: Equatable { case info, success, warning, error }
    enum Action: Equatable { case reconnect, showTransfers, dismiss }

    let id = UUID()
    var style: Style
    var title: String
    var message: String?
    var action: Action?
    var createdAt = Date()

    static func == (lhs: Banner, rhs: Banner) -> Bool { lhs.id == rhs.id }
}

/// Top-level application state: the active NAS, its link health, the
/// feature stores bound to it, and app-wide lifecycle (activation, sleep,
/// network changes, restart/shutdown monitoring).
@MainActor
@Observable
final class AppStore {
    @ObservationIgnored let environment: AppEnvironment
    let settings: SettingsStore
    let connections: ConnectionStore
    let transfers: TransferStore

    private(set) var connection: NASConnection?
    private(set) var linkState: LinkState = .signedOut
    /// The profile NAS Guy is connected to, or trying to reach.
    private(set) var activeProfileID: UUID?
    var section: AppSection = .files
    /// A part of the System page to scroll to ("overview", "storage", …),
    /// set from the sidebar's "On this page" links.
    var systemAnchor: String?
    private(set) var files: FileBrowserStore?
    private(set) var downloads: DownloadStore?
    private(set) var system: SystemMonitorStore?

    var banner: Banner?
    /// Set to open the transfers popover from a banner action.
    var showTransfersRequested = false
    var onboardingFlow: ConnectionFlow?
    var sheetFlow: ConnectionFlow?
    /// Asking whether to quit while transfers run (shown in the main window).
    var isConfirmingQuit = false
    /// Quit was confirmed; the next quit request goes straight through.
    @ObservationIgnored var quitConfirmed = false
    /// Opens the main window when it has been closed. Set by the window.
    @ObservationIgnored var openMainWindow: (() -> Void)?
    var isAppActive = true
    var isWindowKey = true
    private(set) var isCheckingConnection = false

    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var powerTask: Task<Void, Never>?
    @ObservationIgnored private var lifecycleTasks: [Task<Void, Never>] = []
    @ObservationIgnored private let pathObserver = NetworkPathObserver()
    @ObservationIgnored private var started = false

    init(environment: AppEnvironment) {
        self.environment = environment
        #if DEBUG
        let defaults = environment.isFixture ? (UserDefaults(suiteName: "com.macloving.nasguy.fixture") ?? .standard) : .standard
        if environment.isFixture { defaults.removePersistentDomain(forName: "com.macloving.nasguy.fixture") }
        settings = SettingsStore(defaults: defaults)
        #else
        settings = SettingsStore()
        #endif
        connections = ConnectionStore(environment: environment)
        transfers = TransferStore(coordinator: TransferCoordinator(limit: settings.transferConcurrency), repository: environment.history)
        transfers.onUploadsFinished = { [weak self] folder, failures, total in
            self?.files?.uploadsFinished(in: folder, failures: failures, total: total)
        }
        transfers.onDownloadsFinished = { [weak self] failures, total in
            guard failures > 0 else { return }
            self?.post(Banner(style: .warning, title: "\(failures) of \(total) downloads didn’t finish",
                              message: "Open Transfers to see what happened and try again.", action: .showTransfers))
        }
    }

    var activeProfile: NASProfile? { connections.profile(activeProfileID) }

    var needsOnboarding: Bool { connections.profiles.isEmpty && connection == nil }

    var capabilities: CapabilityReport { connection?.capabilities ?? .unknown }

    // MARK: Launch

    func start() {
        guard !started else { return }
        started = true
        observeLifecycle()
        #if DEBUG
        if environment.isFixture { seedFixture() }
        #endif
        if let section = environment.overrides.initialSection.flatMap(AppSection.init(rawValue:)) { self.section = section }
        if needsOnboarding {
            beginOnboarding()
        } else if settings.reopenLastConnection, let id = connections.lastActiveProfileID ?? connections.profiles.first?.id {
            reconnect(profileID: id)
        } else {
            activeProfileID = connections.lastActiveProfileID ?? connections.profiles.first?.id
            linkState = .signedOut
        }
    }

    func beginOnboarding() {
        let flow = connections.makeFlow(purpose: .onboarding)
        flow.onConnected = { [weak self, weak flow] connection, password, token in
            guard let self else { return }
            self.adopt(connection, password: password, token: token, isNew: true)
            if self.onboardingFlow === flow { self.onboardingFlow = nil }
        }
        onboardingFlow = flow
        #if DEBUG
        if environment.isFixture, let step = environment.overrides.onboardingStep { driveOnboarding(flow, to: step) }
        #endif
    }

    func presentAddConnection() {
        let flow = connections.makeFlow(purpose: .add)
        flow.onConnected = { [weak self] connection, password, token in
            guard let self else { return }
            self.sheetFlow = nil
            self.adopt(connection, password: password, token: token, isNew: true)
        }
        sheetFlow = flow
    }

    func dismissSheetFlow() {
        sheetFlow?.cancel()
        sheetFlow = nil
        if case .reconnecting = linkState {
            linkState = .offline(ErrorPresentation(title: "Not connected", message: "Reconnect when you’re ready.", recovery: nil))
        }
    }

    // MARK: Connecting

    /// Adopts a freshly established connection and builds the feature stores.
    private func adopt(_ connection: NASConnection, password: Secret, token: String?, isNew: Bool) {
        powerTask?.cancel()
        reconnectTask?.cancel()
        let previous = self.connection
        tearDownStores()
        if let previous, previous !== connection { Task { await previous.close() } }

        var profile = connection.profile
        profile.lastConnectedAt = .now
        profile.recordRoute(connection.route.candidate)
        connections.upsert(profile)
        if !connections.storeCredentials(for: profile, password: password, deviceToken: token) {
            post(Banner(style: .warning, title: "Your password couldn’t be saved",
                        message: "The Keychain didn’t accept it. NAS Guy will remember it until you quit, then ask again."))
        }
        connections.setLastActive(profile.id)

        self.connection = connection
        activeProfileID = profile.id
        linkState = .connected
        isCheckingConnection = false
        files = FileBrowserStore(app: self, connection: connection)
        downloads = DownloadStore(app: self, connection: connection)
        system = SystemMonitorStore(app: self, connection: connection)
        if !connection.capabilities.files.isAvailable, section == .files {
            section = connection.capabilities.downloads.isAvailable ? .downloads : .system
        }
        // Load Files and Downloads right away rather than on first visit, so
        // switching sections shows content instead of a spinner. Downloads
        // polls slowly while hidden.
        if connection.capabilities.files.isAvailable { files?.start() }
        downloads?.start()
        Log.connection.info("Connected via \(connection.route.candidate.route.rawValue, privacy: .public) route")
        #if DEBUG
        if environment.fixtureMode == .transfers { seedFixtureTransfers() }
        if environment.isFixture { applyDebugOverrides() }
        #endif
    }

    private func tearDownStores() {
        files?.stop()
        downloads?.stop()
        system?.stop()
        files = nil
        downloads = nil
        system = nil
    }

    /// Connects to a saved profile without UI unless the NAS needs a
    /// decision (certificate, verification code, password).
    func reconnect(profileID: UUID) {
        guard let profile = connections.profile(profileID) else { return }
        reconnectTask?.cancel()
        powerTask?.cancel()
        if let current = connection {
            tearDownStores()
            connection = nil
            Task { await current.close() }
        }
        activeProfileID = profileID
        linkState = .reconnecting(attempt: 1)
        isCheckingConnection = true
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (connection, password) = try await self.establishSilently(profile)
                try Task.checkCancellation()
                self.adopt(connection, password: password, token: nil, isNew: false)
            } catch {
                guard !Task.isCancelled else { return }
                self.isCheckingConnection = false
                self.handleReconnectFailure(error.asDSMError, profile: profile)
            }
        }
    }

    func reconnectActive() {
        guard let id = activeProfileID ?? connections.lastActiveProfileID else { return }
        reconnect(profileID: id)
    }

    private func handleReconnectFailure(_ error: DSMError, profile: NASProfile) {
        switch error {
        case .cancelled:
            return
        case _ where error.isConnectivityFailure || error == .nasUnreachable || error == .timeout:
            linkState = .offline(error.presentation)
        default:
            // Needs the user: show the connection sheet at the right step.
            linkState = .offline(error.presentation)
            presentReconnectFlow(profileID: profile.id)
        }
    }

    /// Interactive reconnect (password, certificate, or verification code).
    func presentReconnectFlow(profileID: UUID) {
        let flow = connections.makeFlow(purpose: .reconnect(profileID))
        flow.onConnected = { [weak self] connection, password, token in
            guard let self else { return }
            self.sheetFlow = nil
            self.adopt(connection, password: password, token: token, isNew: false)
        }
        sheetFlow = flow
        if connections.password(for: profileID) != nil { flow.connect() }
    }

    /// Establishes a connection with stored credentials only.
    private func establishSilently(_ profile: NASProfile, forceRefresh: Bool = false) async throws -> (NASConnection, Secret) {
        guard let password = connections.password(for: profile.id) else {
            throw DSMError.sessionExpired
        }
        let service = environment.connectionService
        let prepared = try await service.prepare(profile: profile, pinnedFingerprint: connections.pinnedFingerprint(for: profile.id),
                                                 forceRefresh: forceRefresh) { _ in }
        let pool = SynologySessionPool(client: prepared.client,
                                       credentials: SessionCredentials(account: profile.username, password: password,
                                                                       deviceName: SessionCredentials.defaultDeviceName()),
                                       deviceToken: connections.deviceToken(for: profile.id))
        do {
            _ = try await service.signIn(prepared, pool: pool, otp: nil, trustDevice: false)
        } catch {
            prepared.transport.invalidate()
            throw error
        }
        let (report, warmup) = await service.detect(prepared, pool: pool) { _ in }
        return (NASConnection(prepared: prepared, pool: pool, capabilities: report, warmup: warmup), password)
    }

    /// Switches the active NAS. Active transfers for the previous NAS are cancelled.
    func switchTo(profileID: UUID) {
        guard profileID != activeProfileID || connection == nil else { return }
        if let previous = activeProfileID { transfers.cancelAll(profileID: previous) }
        reconnect(profileID: profileID)
    }

    /// Signs out: logs out sessions, cancels transfers and polling, and
    /// forgets a non-remembered password.
    func signOut() {
        reconnectTask?.cancel()
        powerTask?.cancel()
        if let id = activeProfileID {
            transfers.cancelAll(profileID: id)
            if connections.profile(id)?.rememberPassword == false { connections.clearSessionPassword(id) }
        }
        tearDownStores()
        if let connection {
            Task { await connection.close() }
        }
        connection = nil
        isCheckingConnection = false
        linkState = .signedOut
    }

    /// Signs out of this NAS and forgets the account (password, trusted-device
    /// token, username), then asks for the account to use instead.
    func forgetUser(profileID: UUID) {
        if profileID == activeProfileID { signOut() }
        connections.forgetUser(profileID)
        activeProfileID = profileID
        presentReconnectFlow(profileID: profileID)
    }

    func removeProfile(_ id: UUID) {
        if id == activeProfileID { signOut(); activeProfileID = nil }
        transfers.cancelAll(profileID: id)
        connections.remove(id)
        if connections.profiles.isEmpty {
            beginOnboarding()
        } else if activeProfileID == nil {
            activeProfileID = connections.lastActiveProfileID
        }
    }

    // MARK: Errors

    /// Central routing for errors from feature stores. Connectivity problems
    /// change the link state (one surface, no alert storms); expired
    /// sessions reconnect; other problems become a single banner.
    func report(_ error: DSMError, context: String) {
        switch error {
        case .cancelled:
            return
        case _ where error.isConnectivityFailure || error == .nasUnreachable:
            guard linkState == .connected else { return }
            Log.connection.notice("Lost the connection while \(context, privacy: .public)")
            if let id = activeProfileID { Task { await environment.router.reportFailure(profileID: id) } }
            linkState = .offline(error.presentation)
            files?.pause()
            downloads?.pause()
            system?.pause()
        case .sessionExpired:
            guard linkState == .connected else { return }
            reconnectActive()
        case .invalidCredentials, .disabledAccount, .passwordExpired, .passwordChangeRequired:
            // The account stopped working while connected: ask for it once instead of a banner per refresh.
            guard linkState == .connected, let id = activeProfileID else { return }
            linkState = .offline(error.presentation)
            files?.pause()
            downloads?.pause()
            system?.pause()
            presentReconnectFlow(profileID: id)
        case .untrustedCertificate, .certificateChanged, .hostMismatch:
            linkState = .offline(error.presentation)
            if let id = activeProfileID { presentReconnectFlow(profileID: id) }
        default:
            post(Banner(style: .error, title: error.presentation.title,
                        message: [error.presentation.message, error.presentation.recovery].compactMap { $0 }.joined(separator: " ")))
        }
    }

    /// Shows a banner, ignoring an identical one posted moments ago.
    func post(_ banner: Banner) {
        if let current = self.banner, current.title == banner.title, Date().timeIntervalSince(current.createdAt) < 4 { return }
        self.banner = banner
        let id = banner.id
        let delay: Duration = banner.style == .error || banner.action != nil ? .seconds(12) : .seconds(6)
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            if self?.banner?.id == id { self?.banner = nil }
        }
    }

    // MARK: Power

    /// Submits a restart (exactly once) and watches the NAS come back.
    func restartNAS() async throws {
        guard let connection else { return }
        let profile = connection.profile
        _ = try await connection.power.submit(.restart)
        transfers.cancelAll(profileID: profile.id)
        tearDownStores()
        self.connection = nil
        linkState = .restarting(attempt: 0)
        await connection.pool.invalidateAll()
        connection.transport.invalidate()
        await environment.router.invalidate(profileID: profile.id)
        powerTask = Task { [weak self] in
            let schedule = RetryPolicy.restartReconnect.schedule
            for (attempt, delay) in schedule.enumerated() {
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled else { return }
                self.linkState = .restarting(attempt: attempt + 1)
                do {
                    let (connection, password) = try await self.establishSilently(profile, forceRefresh: true)
                    guard !Task.isCancelled else { await connection.close(); return }
                    self.adopt(connection, password: password, token: nil, isNew: false)
                    self.post(Banner(style: .success, title: "\(profile.displayName) is back online"))
                    return
                } catch let error as DSMError where error == .otpRequired || error.isTrustFailure || error == .invalidCredentials {
                    self.linkState = .offline(error.presentation)
                    self.presentReconnectFlow(profileID: profile.id)
                    return
                } catch {
                    continue
                }
            }
            self?.linkState = .offline(ErrorPresentation(title: "\(profile.displayName) hasn’t come back yet",
                                                         message: "The NAS didn’t respond after restarting.",
                                                         recovery: "Check the NAS, then reconnect."))
        }
    }

    /// Submits a shutdown (exactly once) and waits for the NAS to go away.
    func shutDownNAS() async throws {
        guard let connection else { return }
        let profile = connection.profile
        _ = try await connection.power.submit(.shutdown)
        transfers.cancelAll(profileID: profile.id)
        tearDownStores()
        self.connection = nil
        linkState = .shuttingDown
        await connection.pool.invalidateAll()
        await environment.router.invalidate(profileID: profile.id)
        let endpoint = connection.route.candidate.endpoint
        let transport = connection.transport
        powerTask = Task { [weak self] in
            for _ in 0..<24 {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                do {
                    try await DSMAPIClient.probe(endpoint: endpoint, transport: transport, timeout: 4)
                } catch {
                    transport.invalidate()
                    self?.linkState = .poweredOff
                    return
                }
            }
            transport.invalidate()
            self?.linkState = .offline(ErrorPresentation(title: "\(profile.displayName) is still responding",
                                                         message: "The NAS accepted the shutdown but hasn’t turned off yet.",
                                                         recovery: "Check the NAS before reconnecting."))
        }
    }

    /// Stops automatic reconnection after a restart.
    func stopReconnectAttempts() {
        powerTask?.cancel()
        powerTask = nil
        reconnectTask?.cancel()
        isCheckingConnection = false
        linkState = .offline(ErrorPresentation(title: "Not connected", message: "Automatic reconnection was stopped.", recovery: nil))
    }

    // MARK: Lifecycle

    private func observeLifecycle() {
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        lifecycleTasks.append(Task { [weak self] in
            for await _ in center.notifications(named: NSApplication.didBecomeActiveNotification) {
                self?.isAppActive = true
                self?.resumeAfterActivation()
            }
        })
        lifecycleTasks.append(Task { [weak self] in
            for await _ in center.notifications(named: NSApplication.didResignActiveNotification) {
                self?.isAppActive = false
            }
        })
        lifecycleTasks.append(Task { [weak self] in
            for await _ in workspace.notifications(named: NSWorkspace.willSleepNotification) {
                self?.files?.pause()
                self?.downloads?.pause()
                self?.system?.pause()
            }
        })
        lifecycleTasks.append(Task { [weak self] in
            for await _ in workspace.notifications(named: NSWorkspace.didWakeNotification) {
                await self?.handleWake()
            }
        })
        lifecycleTasks.append(Task { [weak self, changes = pathObserver.changes] in
            for await available in changes {
                await self?.handleNetworkChange(available: available)
            }
        })
    }

    private func resumeAfterActivation() {
        guard linkState == .connected else { return }
        downloads?.resume()
        system?.resume()
    }

    private func handleWake() async {
        await environment.router.invalidateAll()
        guard let connection, linkState == .connected else {
            if case .offline = linkState, activeProfileID != nil { reconnectActive() }
            return
        }
        do {
            try await DSMAPIClient.probe(endpoint: connection.route.candidate.endpoint, transport: connection.transport, timeout: 6)
            files?.resume()
            downloads?.resume()
            system?.resume()
        } catch {
            reconnectActive()
        }
    }

    private func handleNetworkChange(available: Bool) async {
        await environment.router.invalidateAll()
        DiagnosticJournal.note("connection", .info, "Network path changed (available: \(available))")
        if available, case .offline = linkState, activeProfileID != nil, sheetFlow == nil {
            reconnectActive()
        }
    }

    // MARK: Diagnostics

    func diagnosticsReport() async -> String {
        var redactor = Redactor()
        for profile in connections.profiles {
            redactor.register(profile.address, as: "host")
            redactor.register(profile.username, as: "user")
            redactor.register(profile.displayName, as: "nas-name")
        }
        let capabilityLines = connection.map { connection in
            connection.capabilities.rows.map { "\($0.title): \($0.availability.summary)" }
                + ["Route: \(connection.route.candidate.route.rawValue)",
                   "DSM: \(connection.capabilities.dsmVersion ?? "unknown")",
                   "Negotiated: " + connection.capabilities.negotiatedVersions.sorted { $0.key < $1.key }.map { "\($0.key) v\($0.value)" }.joined(separator: ", ")]
        } ?? ["Not connected"]
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let report = DiagnosticsReport(appVersion: "\(version) (\(build))",
                                       osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                                       profiles: connections.diagnosticProfiles, capabilityLines: capabilityLines,
                                       settingsLines: settings.diagnosticLines, events: await DiagnosticJournal.shared.snapshot(),
                                       redactor: redactor)
        return report.render()
    }

    // MARK: Fixtures

    #if DEBUG
    private func seedFixture() {
        guard !environment.overrides.startAtOnboarding else { return }
        let mode = environment.fixtureMode ?? .standard
        let primary = NASProfile(displayName: "Studio NAS", method: .direct, address: "studio-nas.local", port: 5001,
                                 username: mode == .limitedPermissions ? "viewer" : "admin", rememberPassword: true)
        connections.upsert(primary)
        try? environment.vault.setString(FixtureNAS.password, item: .password, profileID: primary.id)
        if mode == .standard || mode == .warnings {
            let secondary = NASProfile(displayName: "Offsite Backup", method: .quickConnect, address: "relay-only",
                                       username: "admin", rememberPassword: true)
            connections.upsert(secondary)
            try? environment.vault.setString(FixtureNAS.password, item: .password, profileID: secondary.id)
        }
        connections.setLastActive(primary.id)
    }

    /// Opens a folder, selects an item, or presents a sheet on launch so UI
    /// tests and screenshots can reach any state deterministically.
    private func applyDebugOverrides() {
        let overrides = environment.overrides
        guard !debugOverridesApplied else { return }
        debugOverridesApplied = true
        if !overrides.fileTabs.isEmpty, let files {
            for path in overrides.fileTabs { files.openTab(path) }
            if let first = files.tabs.first { files.selectTab(first.id) }
        }
        if let path = overrides.initialPath {
            files?.navigate(to: path)
            if let selection = overrides.initialSelection { files?.selectAfterLoad(selection) }
        }
        // A Download Station task ID ("dbid_101") selects that task in Downloads.
        if overrides.initialPath == nil, let selection = overrides.initialSelection, selection.hasPrefix("dbid_") {
            downloads?.selection = [selection]
        }
        switch overrides.showSheet {
        case "addDownload": section = .downloads; downloads?.isAddingDownload = true
        case "newFolder", "rename", "quickLook": files?.debugActionAfterLoad = overrides.showSheet
        case "restart": section = .system; system?.isConfirmingRestart = true
        case "shutdown": section = .system; system?.isConfirmingShutdown = true
        case "addConnection": presentAddConnection()
        case "editQuickConnect":
            // The reconnect form for the QuickConnect fixture, without connecting.
            if let profile = connections.profiles.first(where: { $0.method == .quickConnect }) {
                sheetFlow = connections.makeFlow(purpose: .reconnect(profile.id))
            }
        case "delete", "share", "copyMove": files?.debugActionAfterLoad = overrides.showSheet
        case "quit": isConfirmingQuit = true
        case "transfers": showTransfersRequested = true
        case "selectDownload":
            section = .downloads
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let downloads = self?.downloads, let task = downloads.tasks.first(where: { $0.status == .downloading }) else { return }
                downloads.selection = [task.id]
            }
        case "removeDownload":
            section = .downloads
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let downloads = self?.downloads, let first = downloads.tasks.first else { return }
                downloads.selection = [first.id]
                downloads.requestDelete()
            }
        default: break
        }
    }

    @ObservationIgnored private var debugOverridesApplied = false

    /// Fills onboarding with a fixture account and walks it to `step`, so
    /// screenshots of mid-flow states need no keyboard or pointer input.
    private func driveOnboarding(_ flow: ConnectionFlow, to step: String) {
        switch step {
        case "certificate":
            flow.draft.address = FixtureNAS.selfSignedHost
            flow.draft.username = "admin"
        case "verificationError":
            flow.draft.address = "studio-nas.local"
            flow.draft.username = "otp"
        default:
            flow.draft.address = "studio-nas.local"
            flow.draft.username = "admin"
        }
        flow.draft.password = FixtureNAS.password
        Task { [weak flow] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let flow else { return }
            flow.connect()
            guard step == "verificationError" else { return }
            for _ in 0..<100 {
                if case .verification = flow.phase { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            flow.verificationCode = "000000"
            flow.submitVerificationCode()
        }
    }

    private func seedFixtureTransfers() {
        guard let connection else { return }
        let profileID = connection.profile.id
        let samples: [(String, TransferDirection, Int64, Double)] = [
            ("Q3 Board Deck.key", .upload, 184_000_000, 0.8),
            ("database-2026-09-01.sql.gz", .download, 2_318_004_120, 0.25),
            ("Site Photos.zip", .upload, 912_000_000, 0.55),
            ("Contracts Archive.pdf", .download, 48_000_000, 0),
        ]
        for (name, direction, size, speedFactor) in samples {
            let record = TransferRecord(profileID: profileID, direction: direction,
                                        source: direction == .upload ? "~/Documents/\(name)" : "/Backups/\(name)",
                                        destination: direction == .upload ? "/Projects" : "~/Downloads",
                                        filename: name, totalBytes: size)
            transfers.enqueue(record) { reporter in
                var done: Int64 = 0
                let step = max(Int64(Double(size) * 0.002 * max(speedFactor, 0.05)), 65_536)
                while done < size {
                    try await Task.sleep(for: .milliseconds(120))
                    done = min(size, done + step)
                    reporter.report(completed: done, total: size)
                }
            }
        }
        let failed = TransferRecord(profileID: profileID, direction: .upload, source: "~/Desktop/Locked Report.pdf",
                                    destination: "/Documents", filename: "Locked Report.pdf", totalBytes: 2_400_000)
        transfers.enqueue(failed) { _ in
            try await Task.sleep(for: .milliseconds(400))
            throw DSMError.localFileUnreadable(name: "Locked Report.pdf")
        }
    }
    #endif
}
