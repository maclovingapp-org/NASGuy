import Foundation

/// Creates the HTTP transport for a profile. The live factory builds a
/// dedicated `URLSession` with that profile's certificate pin; fixture mode
/// substitutes a deterministic transport.
protocol TransportFactory: Sendable {
    func makeTransport(for profile: NASProfile, pinnedFingerprint: String?) -> (HTTPTransport, CertificateTrustEvaluator?)
}

struct LiveTransportFactory: TransportFactory {
    func makeTransport(for profile: NASProfile, pinnedFingerprint: String?) -> (HTTPTransport, CertificateTrustEvaluator?) {
        let trust = CertificateTrustEvaluator(pinnedFingerprint: pinnedFingerprint)
        return (URLSessionTransport(trust: trust), trust)
    }
}

/// A NAS that answered, passed TLS, and published its API catalog — but no
/// credentials have been sent yet.
struct PreparedConnection: Sendable {
    let profile: NASProfile
    let route: ResolvedRoute
    let transport: HTTPTransport
    let trust: CertificateTrustEvaluator?
    let client: DSMAPIClient
    let catalog: APICatalog

    /// The session context used for the interactive sign-in.
    var primaryContext: SessionContext {
        if catalog.contains(FileStationService.API.list) { return .fileStation }
        if catalog.contains(DownloadStationService.API.task) { return .downloadStation }
        return .core
    }
}

/// Data read while checking capabilities, handed to the feature stores so
/// the first screen of each section renders without a second round trip.
/// Consumed once; stores fetch fresh data after that.
struct ConnectionWarmup: Sendable {
    var shares: FileListPage?
    var snapshot: SystemSnapshot?
    var storage: StorageSnapshot?
    var sample: UtilizationSample?
    var createdAt = Date()

    /// Only worth showing while it's still current.
    var isFresh: Bool { Date().timeIntervalSince(createdAt) < 60 }
}

/// Everything bound to one live, authenticated connection. Replaced wholesale
/// on reconnect so no stale session or task can leak across connections.
final class NASConnection: Sendable, Identifiable {
    let id = UUID()
    let profile: NASProfile
    let route: ResolvedRoute
    let transport: HTTPTransport
    let trust: CertificateTrustEvaluator?
    let client: DSMAPIClient
    let pool: SynologySessionPool
    let capabilities: CapabilityReport
    let files: FileStationService
    let downloads: DownloadStationService
    let system: SystemInformationService
    let power: PowerControlService
    let thumbnails: ThumbnailLoader
    let warmup: ConnectionWarmup

    init(prepared: PreparedConnection, pool: SynologySessionPool, capabilities: CapabilityReport, warmup: ConnectionWarmup = ConnectionWarmup()) {
        profile = prepared.profile
        route = prepared.route
        transport = prepared.transport
        trust = prepared.trust
        client = prepared.client
        self.pool = pool
        self.capabilities = capabilities
        self.warmup = warmup
        files = FileStationService(caller: pool)
        downloads = DownloadStationService(caller: pool)
        system = SystemInformationService(caller: pool)
        power = PowerControlService(caller: pool)
        thumbnails = ThumbnailLoader(files: FileStationService(caller: pool))
    }

    /// Logs out every session and releases the transport.
    func close() async {
        await pool.signOut()
        transport.invalidate()
    }
}

/// Runs the staged connection flow. Each stage reports progress so the UI
/// can show exactly what's happening; trust decisions and verification codes
/// interrupt the flow with typed errors the UI resolves before resuming.
struct ConnectionService: Sendable {
    let router: ConnectionRouter
    let transports: TransportFactory

    /// Stages 1–3: resolve, establish TLS with a DSM-shaped endpoint, and
    /// build the API catalog. No credentials are involved.
    func prepare(profile: NASProfile, pinnedFingerprint: String?, forceRefresh: Bool = false,
                 progress: @escaping @Sendable (ConnectionStep) async -> Void) async throws -> PreparedConnection {
        await progress(.finding)
        let (transport, trust) = transports.makeTransport(for: profile, pinnedFingerprint: pinnedFingerprint)
        do {
            let route = try await router.route(for: profile, transport: transport, forceRefresh: forceRefresh) {
                await progress(.securing)
            }
            await progress(.discovering)
            let client = DSMAPIClient(endpoint: route.candidate.endpoint, transport: transport)
            let catalog = try await client.discover()
            Log.connection.info("Discovered \(catalog.count, privacy: .public) APIs via \(route.candidate.route.rawValue, privacy: .public) route")
            DiagnosticJournal.note("connection", .info, "Discovered \(catalog.count) APIs")
            return PreparedConnection(profile: profile, route: route, transport: transport, trust: trust, client: client, catalog: catalog)
        } catch {
            transport.invalidate()
            throw error
        }
    }

    /// Stage 4: interactive sign-in (may throw `.otpRequired`).
    func signIn(_ prepared: PreparedConnection, pool: SynologySessionPool, otp: String?, trustDevice: Bool) async throws -> LoginOutcome {
        try await pool.signIn(context: prepared.primaryContext, otp: otp, trustDevice: trustDevice)
    }

    /// Stages 5–7: determine what this account can actually use. Missing
    /// packages and missing permissions degrade individual features instead
    /// of failing the connection.
    func detectCapabilities(_ prepared: PreparedConnection, pool: SynologySessionPool,
                            progress: @escaping @Sendable (ConnectionStep) async -> Void) async -> CapabilityReport {
        await detect(prepared, pool: pool, progress: progress).report
    }

    /// Runs the File Station, Download Station, and system checks
    /// concurrently (each one also warms its own DSM session), and keeps what
    /// they read so the first screen can render without asking again.
    func detect(_ prepared: PreparedConnection, pool: SynologySessionPool,
                progress: @escaping @Sendable (ConnectionStep) async -> Void) async -> (report: CapabilityReport, warmup: ConnectionWarmup) {
        let catalog = prepared.catalog
        var report = CapabilityReport.unknown
        var warmup = ConnectionWarmup()
        for api in [FileStationService.API.list, FileStationService.API.upload, FileStationService.API.sharing,
                    FileStationService.API.compress, FileStationService.API.extract, FileStationService.API.dirSize,
                    DownloadStationService.API.task, SystemInformationService.API.utilization,
                    SystemInformationService.API.storage, SystemInformationService.API.coreSystem, "SYNO.API.Auth"] {
            if let descriptor = catalog.descriptor(for: api) { report.negotiatedVersions[api] = descriptor.maxVersion }
        }

        await progress(.checkingFiles)
        async let filesCheck = Self.checkFiles(catalog: catalog, pool: pool)
        async let downloadsCheck = Self.checkDownloads(catalog: catalog, pool: pool)
        async let systemCheck = Self.checkSystem(catalog: catalog, pool: pool)

        (report.files, warmup.shares) = await filesCheck
        await progress(.checkingDownloads)
        report.downloads = await downloadsCheck
        await progress(.checkingSystem)
        let system = await systemCheck
        report.isAdministrator = system.isAdministrator
        report.dsmVersion = system.snapshot?.dsmVersion
        report.systemMonitoring = system.monitoring
        report.storage = system.storage
        warmup.snapshot = system.snapshot
        warmup.storage = system.storageSnapshot
        warmup.sample = system.sample

        if !catalog.contains(PowerControlService.api) {
            report.powerControls = .unavailable(.apiMissing)
        } else {
            report.powerControls = system.isAdministrator ? .available : .unavailable(.permissionDenied)
        }

        DiagnosticJournal.note("connection", .info, "Capabilities: " + report.rows.map { "\($0.title)=\($0.availability.summary)" }.joined(separator: "; "))
        return (report, warmup)
    }

    private static func checkFiles(catalog: APICatalog, pool: SynologySessionPool) async -> (FeatureAvailability, FileListPage?) {
        guard catalog.contains(FileStationService.API.list) else { return (.unavailable(.apiMissing), nil) }
        do {
            // A full first page doubles as the Files root listing.
            let shares = try await FileStationService(caller: pool).listShares(offset: 0, limit: FileBrowserStore.pageSize, sort: FileSort())
            let availability: FeatureAvailability = catalog.contains(FileStationService.API.upload)
                ? .available : .limited("Available (uploads not supported)")
            return (availability, shares)
        } catch {
            return (.unavailable(reason(for: error.asDSMError, package: nil)), nil)
        }
    }

    private static func checkDownloads(catalog: APICatalog, pool: SynologySessionPool) async -> FeatureAvailability {
        guard catalog.contains(DownloadStationService.API.task) else { return .unavailable(.packageNotInstalled("Download Station")) }
        do {
            try await DownloadStationService(caller: pool).checkAvailability()
            return .available
        } catch {
            return .unavailable(reason(for: error.asDSMError, package: "Download Station"))
        }
    }

    private struct SystemCheck: Sendable {
        var isAdministrator = false
        var snapshot: SystemSnapshot?
        var monitoring: FeatureAvailability = .unavailable(.notVerified)
        var storage: FeatureAvailability = .unavailable(.notVerified)
        var sample: UtilizationSample?
        var storageSnapshot: StorageSnapshot?
    }

    private static func attempt<T: Sendable>(_ body: @Sendable () async throws -> T) async -> Result<T, DSMError> {
        do { return .success(try await body()) } catch { return .failure(error.asDSMError) }
    }

    private static func checkSystem(catalog: APICatalog, pool: SynologySessionPool) async -> SystemCheck {
        let system = SystemInformationService(caller: pool)
        var check = SystemCheck()

        async let access = system.snapshotAndAccess()
        async let utilization: Result<UtilizationSample, DSMError>? = catalog.contains(SystemInformationService.API.utilization)
            ? await attempt { try await system.utilization() } : nil
        async let storage: Result<StorageSnapshot, DSMError>? = catalog.contains(SystemInformationService.API.storage)
            ? await attempt { try await system.storage() } : nil

        (check.snapshot, check.isAdministrator) = await access
        let hasBasics = check.snapshot?.dsmVersion != nil
        switch await utilization {
        case nil:
            check.monitoring = hasBasics ? .limited("Basic information only") : .unavailable(.apiMissing)
        case .success(let sample)?:
            check.monitoring = .available
            check.sample = sample
        case .failure(let error)?:
            let reason = reason(for: error, package: nil)
            check.monitoring = hasBasics && reason == .adminRequired ? .limited("Basic information only") : .unavailable(reason)
        }
        switch await storage {
        case nil:
            check.storage = .unavailable(.apiMissing)
        case .success(let snapshot)?:
            check.storage = .available
            check.storageSnapshot = snapshot
        case .failure(let error)?:
            check.storage = .unavailable(reason(for: error, package: nil))
        }
        return check
    }

    static func reason(for error: DSMError, package: String?) -> UnavailableReason {
        switch error {
        case .permissionDenied: return package == nil ? .adminRequired : .permissionDenied
        case .apiUnavailable: return package.map { .packageNotInstalled($0) } ?? .apiMissing
        case .unsupportedAPIVersion: return .unsupportedVersion
        default: return .failed(error.presentation)
        }
    }
}

extension ConnectionRouter {
    /// Variant with a callback fired once candidates are known and TLS probing begins.
    func route(for profile: NASProfile, transport: HTTPTransport, forceRefresh: Bool,
               probing: @escaping @Sendable () async -> Void) async throws -> ResolvedRoute {
        await probing()
        return try await route(for: profile, transport: transport, forceRefresh: forceRefresh)
    }
}
