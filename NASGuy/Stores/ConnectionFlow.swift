import Foundation
import Observation

/// A certificate decision the user must make before any credentials are sent.
struct CertificatePrompt: Equatable {
    var info: CertificateInfo
    /// Set when a pinned certificate changed; shown next to the new one.
    var previousFingerprint: String?
    var isHostMismatch: Bool

    var isChange: Bool { previousFingerprint != nil }
}

/// One attempt to connect (onboarding, Add Connection, reconnect, or test).
///
/// Phases: form → working (finding → securing → discovering → signing in →
/// checking features) → optional certificate decision → optional
/// verification code → capability summary → done. Input is preserved across
/// every detour; the password lives only in memory until the user chooses to
/// remember it.
@MainActor
@Observable
final class ConnectionFlow: Identifiable {
    enum Purpose: Equatable {
        case onboarding
        case add
        case reconnect(UUID)
        case test(UUID)
    }

    enum Phase: Equatable {
        case form
        case working
        case certificate(CertificatePrompt)
        case verification
        case summary(CapabilityReport)
        case tested(CapabilityReport)
        case done
    }

    let id = UUID()
    let purpose: Purpose
    var draft: ConnectionDraft
    private(set) var phase: Phase = .form {
        didSet { if phase != oldValue { onPhaseChange?(phase) } }
    }
    private(set) var currentStep: ConnectionStep?
    private(set) var completedSteps: [ConnectionStep] = []
    var fieldIssues: [ConnectionDraft.Field: String] = [:]
    private(set) var formError: ErrorPresentation?
    var verificationCode = ""
    private(set) var verificationError: String?
    private(set) var route: ConnectionRoute?
    var hostnameMismatchAcknowledged = false

    @ObservationIgnored private let store: ConnectionStore
    @ObservationIgnored private let service: ConnectionService
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var prepared: PreparedConnection?
    @ObservationIgnored private var pool: SynologySessionPool?
    @ObservationIgnored private var outcome: LoginOutcome?
    @ObservationIgnored private var report: CapabilityReport?
    @ObservationIgnored private var warmup: ConnectionWarmup?
    @ObservationIgnored private var password: Secret?
    @ObservationIgnored private var pinCreatedByFlow = false
    @ObservationIgnored private var profile: NASProfile?

    /// Receives the finished connection. The flow hands over ownership of the
    /// pool and transport at this point.
    @ObservationIgnored var onConnected: ((NASConnection, Secret, String?) -> Void)?
    /// Called when a reconnect can't complete without the user (e.g. offline).
    @ObservationIgnored var onUnresolvedFailure: ((DSMError) -> Void)?
    @ObservationIgnored var onPhaseChange: ((Phase) -> Void)?

    init(purpose: Purpose, draft: ConnectionDraft, store: ConnectionStore, service: ConnectionService) {
        self.purpose = purpose
        self.draft = draft
        self.store = store
        self.service = service
    }

    var isWorking: Bool { phase == .working }

    var isReconnect: Bool {
        if case .reconnect = purpose { return true }
        return false
    }

    var existingProfile: NASProfile? {
        switch purpose {
        case .reconnect(let id), .test(let id): store.profile(id)
        default: store.profile(draft.profileID)
        }
    }

    // MARK: Actions

    /// Whether a saved password can actually be read for this NAS. (Locally
    /// signed rebuilds can lose access to earlier Keychain items.)
    /// Read once when the flow opens, not on every redraw of the form.
    @ObservationIgnored private(set) lazy var hasSavedPassword: Bool =
        draft.isExisting && store.password(for: draft.profileID) != nil

    /// Whether this NAS has a signed-in account worth forgetting.
    var canForgetUser: Bool { draft.isExisting && (!draft.username.isEmpty || hasSavedPassword) }

    /// Forgets the saved account for this NAS and clears the form so another
    /// account can sign in. The NAS and its certificate decision stay.
    func forgetUser() {
        guard draft.isExisting else { return }
        store.forgetUser(draft.profileID)
        draft.username = ""
        draft.password = ""
        hasSavedPassword = false
        fieldIssues = [:]
        formError = nil
    }

    /// Validates the form and starts connecting.
    func connect() {
        let needsPassword = !(draft.isExisting && draft.password.isEmpty && store.password(for: draft.profileID) != nil)
        fieldIssues = draft.issues(requirePassword: needsPassword)
        guard fieldIssues.isEmpty else { return }
        formError = nil
        let secret = draft.password.isEmpty ? store.password(for: draft.profileID) : Secret(draft.password)
        guard let secret else {
            fieldIssues[.password] = ProfileValidation.Issue.missingPassword.message
            return
        }
        password = secret
        profile = draft.makeProfile(existing: existingProfile)
        resetConnectionState()
        run(otp: nil)
    }

    /// Reconnects a saved profile without showing the form unless needed.
    func reconnectSilently() {
        guard let saved = existingProfile else { return }
        profile = saved
        guard let secret = store.password(for: saved.id) else {
            formError = ErrorPresentation(title: "Enter your password", message: "NAS Guy doesn’t have a saved password for \(saved.displayName).", recovery: nil)
            phase = .form
            return
        }
        password = secret
        resetConnectionState()
        run(otp: nil)
    }

    func trustCertificate() {
        guard case .certificate(let prompt) = phase, let profile else { return }
        if prompt.isHostMismatch || !prompt.info.hostnameMatches {
            guard hostnameMismatchAcknowledged else { return }
        }
        pinCreatedByFlow = pinCreatedByFlow || store.pinnedFingerprint(for: profile.id) == nil
        store.storePin(prompt.info.sha256Fingerprint, for: profile.id)
        DiagnosticJournal.note("connection", .info, prompt.isChange ? "Pinned certificate replaced by user" : "Certificate pinned by user")
        hostnameMismatchAcknowledged = false
        resetConnectionState()
        run(otp: nil)
    }

    func submitVerificationCode() {
        let code = verificationCode.filter(\.isNumber)
        guard code.count >= 6 else {
            verificationError = "Enter the 6-digit code from your authenticator app."
            return
        }
        verificationError = nil
        run(otp: code)
    }

    /// Leaves the verification or certificate step without losing the form.
    func returnToForm() {
        task?.cancel()
        verificationCode = ""
        verificationError = nil
        discardConnection()
        phase = .form
        currentStep = nil
    }

    func cancel() {
        task?.cancel()
        discardConnection()
        if pinCreatedByFlow, !draft.isExisting, store.profile(draft.profileID) == nil {
            store.removePin(draft.profileID)
        }
        password = nil
    }

    /// Completes the flow from the capability summary.
    func finish() {
        guard let prepared, let pool, let report, let password else { return }
        var profile = prepared.profile
        profile.lastConnectedAt = .now
        profile.recordRoute(prepared.route.candidate)
        let connection = NASConnection(prepared: PreparedConnection(profile: profile, route: prepared.route, transport: prepared.transport,
                                                                    trust: prepared.trust, client: prepared.client, catalog: prepared.catalog),
                                       pool: pool, capabilities: report, warmup: warmup ?? ConnectionWarmup())
        let token = outcome?.deviceToken
        self.prepared = nil
        self.pool = nil
        phase = .done
        onConnected?(connection, password, token)
    }

    // MARK: Engine

    private func resetConnectionState() {
        discardConnection()
        completedSteps = []
        currentStep = nil
        verificationCode = ""
        verificationError = nil
    }

    private func discardConnection() {
        let transport = prepared?.transport
        if let pool {
            // Log out before releasing the transport the logout travels on.
            Task {
                await pool.signOut()
                transport?.invalidate()
            }
        } else {
            transport?.invalidate()
        }
        prepared = nil
        pool = nil
        outcome = nil
        report = nil
    }

    private func advance(to step: ConnectionStep) {
        if let currentStep, currentStep != step, !completedSteps.contains(currentStep) { completedSteps.append(currentStep) }
        currentStep = step
    }

    private func run(otp: String?) {
        guard let profile, let password else { return }
        task?.cancel()
        phase = .working
        let store = self.store
        let service = self.service
        let trustDevice = draft.trustThisMac
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if self.prepared == nil {
                    let prepared = try await service.prepare(profile: profile, pinnedFingerprint: store.pinnedFingerprint(for: profile.id)) { step in
                        await MainActor.run { self.advance(to: step) }
                    }
                    try Task.checkCancellation()
                    self.prepared = prepared
                    self.route = prepared.route.candidate.route
                }
                guard let prepared = self.prepared else { return }
                self.advance(to: .signingIn)
                if self.pool == nil {
                    self.pool = SynologySessionPool(
                        client: prepared.client,
                        credentials: SessionCredentials(account: profile.username, password: password, deviceName: SessionCredentials.defaultDeviceName()),
                        deviceToken: store.deviceToken(for: profile.id))
                }
                guard let pool = self.pool else { return }
                let outcome = try await service.signIn(prepared, pool: pool, otp: otp, trustDevice: trustDevice)
                try Task.checkCancellation()
                self.outcome = outcome
                let (report, warmup) = await service.detect(prepared, pool: pool) { step in
                    await MainActor.run { self.advance(to: step) }
                }
                self.warmup = warmup
                try Task.checkCancellation()
                if let currentStep = self.currentStep, !self.completedSteps.contains(currentStep) { self.completedSteps.append(currentStep) }
                self.currentStep = nil
                guard report.hasUsefulFeature else {
                    self.discardConnection()
                    self.fail(.permissionDenied(feature: "Files, Downloads, or System"))
                    return
                }
                self.report = report
                switch self.purpose {
                case .reconnect:
                    self.finish()
                case .test:
                    self.phase = .tested(report)
                    self.discardConnection()
                case .onboarding, .add:
                    self.phase = .summary(report)
                }
            } catch {
                self.handle(error.asDSMError)
            }
        }
    }

    private func handle(_ error: DSMError) {
        currentStep = nil
        switch error {
        case .cancelled:
            return
        case .otpRequired:
            // Keep the prepared endpoint and pool; only the code is missing.
            verificationError = nil
            phase = .verification
        case .invalidOTP:
            verificationCode = ""
            verificationError = error.presentation.message + " " + (error.presentation.recovery ?? "")
            phase = .verification
        case .untrustedCertificate(let info):
            discardConnection()
            hostnameMismatchAcknowledged = false
            phase = .certificate(CertificatePrompt(info: info, previousFingerprint: nil, isHostMismatch: !info.hostnameMatches))
        case .hostMismatch(let info):
            discardConnection()
            hostnameMismatchAcknowledged = false
            phase = .certificate(CertificatePrompt(info: info, previousFingerprint: nil, isHostMismatch: true))
        case .certificateChanged(let pinned, let info):
            discardConnection()
            hostnameMismatchAcknowledged = false
            phase = .certificate(CertificatePrompt(info: info, previousFingerprint: pinned, isHostMismatch: !info.hostnameMatches))
        default:
            discardConnection()
            fail(error)
        }
    }

    private func fail(_ error: DSMError) {
        formError = error.presentation
        switch error {
        case .invalidCredentials, .passwordExpired, .passwordChangeRequired, .disabledAccount:
            fieldIssues[.password] = error.presentation.title
            draft.password = ""
        default:
            break
        }
        phase = .form
        if isReconnect, error.isConnectivityFailure || error == .nasUnreachable || error == .timeout {
            onUnresolvedFailure?(error)
        }
    }
}
