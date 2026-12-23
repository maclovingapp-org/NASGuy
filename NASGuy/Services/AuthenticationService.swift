import Foundation

/// Signs in and out through `SYNO.API.Auth`.
///
/// Credentials are sent only in POST bodies, only to an endpoint that has
/// already passed DSM probing and TLS validation. Nothing here logs account
/// names, passwords, OTP codes, session IDs, SynoTokens, or device tokens.
struct AuthenticationService: Sendable {
    let client: DSMAPIClient
    /// SYNO.API.Auth versions NAS Guy implements: v3 adds OTP, v6 adds device
    /// tokens and SynoToken, v7 is DSM 7.
    static let supportedVersions = 3...7

    func login(context: SessionContext, credentials: SessionCredentials, otp: String?,
               deviceToken: String?, requestDeviceToken: Bool) async throws -> LoginOutcome {
        let version = try await client.negotiate("SYNO.API.Auth", supported: Self.supportedVersions)
        var request = SynologyRequest(api: "SYNO.API.Auth", method: "login", version: version,
                                      context: nil, timeout: 30)
        request.add("account", .string(credentials.account))
        credentials.password.withValue { request.add("passwd", .string($0)) }
        request.add("session", .string(context.rawValue))
        request.add("format", .string("sid"))
        if version >= 6 {
            request.add("enable_syno_token", .string("yes"))
        }
        if let otp = otp?.trimmingCharacters(in: .whitespaces), !otp.isEmpty {
            request.add("otp_code", .string(otp))
            if requestDeviceToken, version >= 6 {
                request.add("enable_device_token", .string("yes"))
                request.add("device_name", .string(credentials.deviceName))
            }
        }
        if let deviceToken, version >= 6 {
            request.add("device_id", .string(deviceToken))
            request.add("device_name", .string(credentials.deviceName))
        }

        let data: JSONValue
        do {
            data = try await client.send(request, session: nil)
        } catch let error as DSMError {
            Log.auth.notice("Sign-in for context \(context.rawValue, privacy: .public) failed: \(String(describing: error.presentation.title), privacy: .public)")
            DiagnosticJournal.note("auth", .warning, "Sign-in failed (\(context.rawValue)): \(error.presentation.title)")
            throw error
        }

        guard let sid = data["sid"]?.nonEmptyString else {
            throw DSMError.malformedResponse("Sign-in succeeded without a session")
        }
        let token = data.first("synotoken", "SynoToken")?.nonEmptyString
        let device = data.first("did", "device_id")?.nonEmptyString
        Log.auth.info("Signed in for context \(context.rawValue, privacy: .public) with API v\(version, privacy: .public)")
        DiagnosticJournal.note("auth", .info, "Signed in (\(context.rawValue), v\(version), token=\(token != nil), device=\(device != nil))")
        return LoginOutcome(session: SynologySession(context: context, sid: sid, synoToken: token), deviceToken: device)
    }

    /// Ends a session. Failures are ignored: the session is discarded locally
    /// either way and DSM expires it on its own.
    func logout(_ session: SynologySession) async {
        guard !session.isShared,
              let version = try? await client.negotiate("SYNO.API.Auth", supported: 1...7) else { return }
        var request = SynologyRequest(api: "SYNO.API.Auth", method: "logout", version: version,
                                      context: nil, timeout: 8)
        request.add("session", .string(session.context.rawValue))
        _ = try? await client.send(request, session: session)
        Log.auth.info("Signed out of context \(session.context.rawValue, privacy: .public)")
    }
}
