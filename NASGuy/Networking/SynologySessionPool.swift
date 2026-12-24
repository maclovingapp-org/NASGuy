import Foundation

/// What services need from an authenticated connection. Abstracted so each
/// service can be tested against a scripted caller.
protocol DSMCalling: Sendable {
    func call(_ request: SynologyRequest) async throws -> JSONValue
    func negotiate(_ api: String, supported: ClosedRange<Int>) async throws -> Int
    func descriptor(for api: String) async -> APIDescriptor?
    func download(_ request: SynologyRequest, into fileURL: URL, progress: @escaping TransferProgressHandler) async throws -> DownloadResult
    func upload(_ request: SynologyRequest, file: MultipartBody.FilePart, progress: @escaping TransferProgressHandler) async throws -> JSONValue
}

extension DSMCalling {
    func supports(_ api: String) async -> Bool {
        await descriptor(for: api) != nil
    }
}

/// Owns the DSM sessions for the active connection, keyed by service context.
///
/// - The first (interactive) sign-in may involve a verification code.
/// - Other contexts sign in lazily with the in-memory credentials and the
///   trusted-device token when available. If that would require another
///   verification code, the context reuses the primary session instead of
///   prompting again.
/// - After an expired-session response, it signs in again once and sends the
///   request again. DSM checks the session before it dispatches a request, so a
///   session error (codes 106, 107, 119, 150) means nothing was done and the
///   request is safe to send once more, even when it changes something. Errors
///   that leave the outcome unknown (timeouts, dropped connections) are never
///   retried here.
actor SynologySessionPool: DSMCalling {
    nonisolated let client: DSMAPIClient
    private let auth: AuthenticationService
    private var credentials: SessionCredentials?
    private var deviceToken: String?
    private var sessions: [SessionContext: SynologySession] = [:]
    private var primaryContext: SessionContext?
    private var pendingLogins: [SessionContext: Task<SynologySession, Error>] = [:]
    /// Set once DSM has refused the saved account (a changed password, a disabled account). Screens that
    /// refresh every few seconds would otherwise sign in with it over and over until DSM's Auto Block
    /// shuts this Mac out. Cleared by the next sign-in the user makes.
    private var refusal: DSMError?

    init(client: DSMAPIClient, credentials: SessionCredentials, deviceToken: String?) {
        self.client = client
        self.auth = AuthenticationService(client: client)
        self.credentials = credentials
        self.deviceToken = deviceToken
    }

    // MARK: Interactive sign-in

    /// The primary sign-in, possibly with a verification code. Throws
    /// `.otpRequired` / `.invalidOTP` for the UI to handle.
    func signIn(context: SessionContext, otp: String?, trustDevice: Bool) async throws -> LoginOutcome {
        guard let credentials else { throw DSMError.sessionExpired }
        refusal = nil
        let outcome = try await auth.login(context: context, credentials: credentials, otp: otp,
                                           deviceToken: deviceToken, requestDeviceToken: trustDevice)
        sessions[context] = outcome.session
        primaryContext = context
        if let token = outcome.deviceToken { deviceToken = token }
        return outcome
    }

    var hasPrimarySession: Bool { primaryContext.flatMap { sessions[$0] } != nil }

    var currentDeviceToken: String? { deviceToken }

    /// Discards sessions without contacting the NAS (e.g. after a restart).
    func invalidateAll() {
        sessions.removeAll()
        pendingLogins.values.forEach { $0.cancel() }
        pendingLogins.removeAll()
    }

    /// Signs back in non-interactively (after reconnecting). Throws
    /// `.otpRequired` when a verification code is needed and no trusted-device
    /// token is available.
    func reauthenticate() async throws {
        invalidateAll()
        let context = primaryContext ?? .fileStation
        _ = try await signIn(context: context, otp: nil, trustDevice: false)
    }

    /// Logs out every session and wipes the in-memory password.
    func signOut() async {
        let active = sessions.values.filter { !$0.isShared }
        invalidateAll()
        for session in active { await auth.logout(session) }
        credentials?.password.wipe()
        credentials = nil
        primaryContext = nil
    }

    // MARK: Sessions

    func session(for context: SessionContext) async throws -> SynologySession {
        if let session = sessions[context] { return session }
        if let pending = pendingLogins[context] {
            do {
                return try await pending.value
            } catch DSMError.otpRequired {
                // The caller that started this sign-in has fallen back to the
                // shared primary session by now; use the same one.
                if let shared = sessions[context] { return shared }
                throw DSMError.otpRequired
            }
        }
        if let refusal { throw refusal }
        guard let credentials else { throw DSMError.sessionExpired }
        let auth = self.auth
        let token = deviceToken
        let task = Task { () throws -> SynologySession in
            try await auth.login(context: context, credentials: credentials, otp: nil, deviceToken: token, requestDeviceToken: false).session
        }
        pendingLogins[context] = task
        defer { pendingLogins[context] = nil }
        do {
            let session = try await task.value
            sessions[context] = session
            if primaryContext == nil { primaryContext = context }
            return session
        } catch DSMError.otpRequired {
            // A separate sign-in would need another verification code; reuse
            // the primary session for this context instead of prompting again.
            if let primary = primaryContext, let primarySession = sessions[primary] {
                let shared = primarySession.shared(as: context)
                sessions[context] = shared
                DiagnosticJournal.note("auth", .info, "Context \(context.rawValue) shares the primary session (OTP account)")
                return shared
            }
            throw DSMError.otpRequired
        } catch {
            noteRefusal(error)
            throw error
        }
    }

    private func noteRefusal(_ error: Error) {
        switch error.asDSMError {
        case .invalidCredentials, .disabledAccount, .blockedSourceIP, .passwordExpired, .passwordChangeRequired: refusal = error.asDSMError
        default: break
        }
    }

    // MARK: DSMCalling

    func negotiate(_ api: String, supported: ClosedRange<Int>) async throws -> Int {
        try await client.negotiate(api, supported: supported)
    }

    func descriptor(for api: String) async -> APIDescriptor? {
        await client.descriptor(for: api)
    }

    func call(_ request: SynologyRequest) async throws -> JSONValue {
        guard let context = request.context else {
            return try await client.send(request, session: nil)
        }
        let session = try await session(for: context)
        do {
            return try await client.send(request, session: session)
        } catch DSMError.sessionExpired {
            try await renew(context: context, expired: session)
            Log.auth.notice("Session renewed; sending \(request.api, privacy: .public).\(request.method, privacy: .public) again")
            return try await client.send(request, session: try await self.session(for: context))
        }
    }

    func download(_ request: SynologyRequest, into fileURL: URL, progress: @escaping TransferProgressHandler) async throws -> DownloadResult {
        let context = request.context ?? .fileStation
        let session = try await session(for: context)
        do {
            return try await client.download(request, session: session, into: fileURL, progress: progress)
        } catch DSMError.sessionExpired {
            try await renew(context: context, expired: session)
            return try await client.download(request, session: try await self.session(for: context), into: fileURL, progress: progress)
        }
    }

    func upload(_ request: SynologyRequest, file: MultipartBody.FilePart, progress: @escaping TransferProgressHandler) async throws -> JSONValue {
        let context = request.context ?? .fileStation
        let session = try await session(for: context)
        do {
            return try await client.upload(request, session: session, file: file, progress: progress)
        } catch DSMError.sessionExpired {
            // DSM refused the upload before storing anything; send the file again.
            try await renew(context: context, expired: session)
            return try await client.upload(request, session: try await self.session(for: context), file: file, progress: progress)
        }
    }

    /// Replaces an expired session once. If the expired session was shared or
    /// primary, the primary is renewed (which may require a verification code
    /// the user must supply, surfaced as `.sessionExpired`).
    private func renew(context: SessionContext, expired: SynologySession) async throws {
        // Another caller may already have renewed it.
        if let current = sessions[context], current.sid != expired.sid { return }
        sessions[context] = nil
        if expired.isShared || context == primaryContext {
            for (key, value) in sessions where value.sid == expired.sid { sessions[key] = nil }
            if let refusal { throw refusal }
            guard let credentials else { throw DSMError.sessionExpired }
            let primary = primaryContext ?? context
            do {
                let outcome = try await auth.login(context: primary, credentials: credentials, otp: nil,
                                                   deviceToken: deviceToken, requestDeviceToken: false)
                sessions[primary] = outcome.session
            } catch DSMError.otpRequired {
                throw DSMError.sessionExpired
            } catch {
                noteRefusal(error)
                throw error
            }
        }
        DiagnosticJournal.note("auth", .info, "Session renewed for \(context.rawValue)")
    }
}
