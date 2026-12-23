import Foundation
import Observation

/// System information, rolling CPU/memory history, storage health, and power
/// controls for one connection.
@MainActor
@Observable
final class SystemMonitorStore {
    @ObservationIgnored private weak var app: AppStore?
    @ObservationIgnored let connection: NASConnection
    private var service: SystemInformationService { connection.system }

    private(set) var snapshot: SystemSnapshot?
    private(set) var snapshotError: ErrorPresentation?
    private(set) var storage: StorageSnapshot?
    private(set) var storageError: ErrorPresentation?
    private(set) var samples: [UtilizationSample] = []
    private(set) var utilizationError: ErrorPresentation?
    private(set) var hasLoaded = false
    private(set) var isRefreshing = false

    var isConfirmingRestart = false
    var isConfirmingShutdown = false
    private(set) var powerInFlight: PowerAction?
    var powerError: ErrorPresentation?

    /// Roughly two to four minutes of history depending on cadence; kept in
    /// memory only.
    static let historyLimit = 90

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var lastSlowRefresh = Date.distantPast
    @ObservationIgnored private var paused = false

    init(app: AppStore, connection: NASConnection) {
        self.app = app
        self.connection = connection
        // Start from what the connection checks just read, so System has
        // content the moment it's opened; polling takes over from there.
        let warmup = connection.warmup
        guard warmup.isFresh, let snapshot = warmup.snapshot else { return }
        self.snapshot = snapshot
        storage = warmup.storage
        if let sample = warmup.sample { samples = [sample] }
        hasLoaded = true
        if warmup.storage != nil || !connection.capabilities.storage.isAvailable {
            lastSlowRefresh = warmup.createdAt
        }
    }

    var capabilities: CapabilityReport { connection.capabilities }
    var monitoringAvailable: Bool { capabilities.systemMonitoring == .available }
    var powerAvailable: Bool { capabilities.powerControls.isAvailable && app?.linkState == .connected && powerInFlight == nil }
    var nasName: String { connection.profile.displayName }
    var route: ConnectionRoute { connection.route.candidate.route }

    var latest: UtilizationSample? { samples.last }

    var overall: OverallHealth {
        OverallHealth.evaluate(system: snapshot, storage: storage, storageAvailable: capabilities.storage.isAvailable)
    }

    // MARK: Polling

    func start() {
        guard pollTask == nil else { return }
        paused = false
        pollTask = Task { [weak self] in await self?.pollLoop() }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    func pause() {
        paused = true
        stop()
    }

    func resume() {
        paused = false
        guard app?.linkState == .connected else { return }
        stop()
        pollTask = Task { [weak self] in await self?.pollLoop() }
    }

    func visibilityChanged() {
        guard !paused else { return }
        resume()
    }

    func refresh() {
        lastSlowRefresh = .distantPast
        resume()
    }

    /// Every ~2 s while System is visible in the key window, 15 s when the
    /// window isn't key, and paused when hidden or the app is inactive
    /// (returns nil).
    var utilizationInterval: Duration? {
        guard let app, app.isAppActive, app.section == .system else { return nil }
        return app.isWindowKey ? .seconds(2) : .seconds(15)
    }

    private func pollLoop() async {
        while !Task.isCancelled {
            if Date().timeIntervalSince(lastSlowRefresh) > 60 {
                lastSlowRefresh = .now
                await loadSlow()
            }
            if monitoringAvailable, utilizationInterval != nil {
                await sampleUtilization()
            }
            if !hasLoaded { hasLoaded = true }
            guard let interval = utilizationInterval else {
                // Hidden or inactive: wait for visibility changes instead of polling.
                return
            }
            try? await Task.sleep(for: interval)
        }
    }

    private func loadSlow() async {
        isRefreshing = true
        defer { isRefreshing = false }
        let service = self.service
        let wantsStorage = capabilities.storage.isAvailable
        // Independent requests: ask for both at once.
        async let snapshotResult = Self.attempt { try await service.snapshot() }
        async let storageResult = wantsStorage ? Self.attempt { try await service.storage() } : nil
        switch await snapshotResult {
        case .success(let fresh):
            if snapshot != fresh { snapshot = fresh }
            snapshotError = nil
        case .failure(let mapped):
            if !mapped.isCancellation {
                snapshotError = mapped.presentation
                if mapped.isConnectivityFailure { app?.report(mapped, context: "reading system information"); return }
            }
        }
        switch await storageResult {
        case .success(let fresh)?:
            if storage != fresh { storage = fresh }
            storageError = nil
        case .failure(let mapped)?:
            guard !mapped.isCancellation else { return }
            storageError = mapped.presentation
            if mapped.isConnectivityFailure { app?.report(mapped, context: "reading storage") }
        case nil:
            break
        }
    }

    nonisolated private static func attempt<T: Sendable>(_ body: @Sendable () async throws -> T) async -> Result<T, DSMError> {
        do { return .success(try await body()) } catch { return .failure(error.asDSMError) }
    }

    private func sampleUtilization() async {
        do {
            let sample = try await service.utilization()
            samples.append(sample)
            if samples.count > Self.historyLimit { samples.removeFirst(samples.count - Self.historyLimit) }
            utilizationError = nil
        } catch {
            let mapped = error.asDSMError
            guard !mapped.isCancellation else { return }
            utilizationError = mapped.presentation
            if mapped.isConnectivityFailure { app?.report(mapped, context: "reading performance") }
        }
    }

    // MARK: Power

    func restart() {
        guard powerInFlight == nil, let app else { return }
        isConfirmingRestart = false
        powerInFlight = .restart
        Task {
            do {
                try await app.restartNAS()
            } catch {
                self.powerError = Self.powerFailure(error, action: .restart)
            }
            self.powerInFlight = nil
        }
    }

    func shutDown() {
        guard powerInFlight == nil, let app else { return }
        isConfirmingShutdown = false
        powerInFlight = .shutdown
        Task {
            do {
                try await app.shutDownNAS()
            } catch {
                self.powerError = Self.powerFailure(error, action: .shutdown)
            }
            self.powerInFlight = nil
        }
    }

    private static func powerFailure(_ error: Error, action: PowerAction) -> ErrorPresentation {
        if error is PowerControlService.PowerError {
            return ErrorPresentation(title: "Already requested", message: "This \(action == .restart ? "restart" : "shutdown") was already sent. NAS Guy won’t send it twice.", recovery: nil)
        }
        let mapped = error.asDSMError
        return ErrorPresentation(title: action == .restart ? "The NAS didn’t accept the restart" : "The NAS didn’t accept the shutdown",
                                 message: mapped.presentation.message, recovery: mapped.presentation.recovery)
    }

    // MARK: Accessibility

    var chartSummary: String {
        let cpuValues = samples.compactMap(\.cpu)
        let memoryValues = samples.compactMap(\.memory)
        guard !cpuValues.isEmpty || !memoryValues.isEmpty else { return "No performance samples yet." }
        var parts: [String] = []
        if let current = cpuValues.last, let peak = cpuValues.max() {
            parts.append("CPU \(Int(current.rounded())) percent now, peak \(Int(peak.rounded())) percent")
        }
        if let current = memoryValues.last {
            parts.append("memory \(Int(current.rounded())) percent in use")
        }
        return parts.joined(separator: "; ") + " over the last \(samples.count) samples."
    }
}
