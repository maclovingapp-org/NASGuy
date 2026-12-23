import Foundation
import SystemConfiguration

/// An authenticated DSM session. Held in memory only; never persisted, never
/// logged (its description is redacted).
struct SynologySession: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let context: SessionContext
    let sid: String
    let synoToken: String?
    let createdAt: Date
    /// True when this context reuses another context's session because a
    /// separate sign-in would have required a new verification code.
    let isShared: Bool

    init(context: SessionContext, sid: String, synoToken: String?, createdAt: Date = .now, isShared: Bool = false) {
        self.context = context
        self.sid = sid
        self.synoToken = synoToken
        self.createdAt = createdAt
        self.isShared = isShared
    }

    func shared(as context: SessionContext) -> SynologySession {
        SynologySession(context: context, sid: sid, synoToken: synoToken, createdAt: createdAt, isShared: true)
    }

    var description: String { "SynologySession(\(context.rawValue), shared: \(isShared))" }
    var debugDescription: String { description }
}

/// Credentials held in process memory for the active connection.
struct SessionCredentials: Sendable {
    var account: String
    var password: Secret
    var deviceName: String

    static func defaultDeviceName() -> String {
        // SCDynamicStore is fast and local; Host.current() can block on DNS.
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
        return "NAS Guy on \(name)"
    }
}

/// The result of an interactive sign-in.
struct LoginOutcome: Sendable {
    var session: SynologySession
    /// Trusted-device identifier returned by DSM when "Trust this Mac" was
    /// requested alongside a verification code.
    var deviceToken: String?
}
