import Foundation

/// A visible step while establishing a connection. Shown progressively so the
/// user always knows what NAS Guy is doing.
enum ConnectionStep: Int, CaseIterable, Sendable, Comparable {
    case finding
    case securing
    case discovering
    case signingIn
    case checkingFiles
    case checkingDownloads
    case checkingSystem

    static func < (lhs: ConnectionStep, rhs: ConnectionStep) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .finding: "Finding your NAS"
        case .securing: "Establishing a secure connection"
        case .discovering: "Discovering DSM services"
        case .signingIn: "Signing in"
        case .checkingFiles: "Checking File Station"
        case .checkingDownloads: "Checking Download Station"
        case .checkingSystem: "Checking system access"
        }
    }
}

/// Health of the link to the active NAS once a connection has been made.
enum LinkState: Equatable, Sendable {
    case connected
    case reconnecting(attempt: Int)
    case offline(ErrorPresentation)
    case restarting(attempt: Int)
    case shuttingDown
    case poweredOff
    case signedOut

    var isUsable: Bool { self == .connected }

    var title: String {
        switch self {
        case .connected: "Connected"
        case .reconnecting: "Reconnecting…"
        case .offline: "Offline"
        case .restarting: "Restarting"
        case .shuttingDown: "Shutting down"
        case .poweredOff: "Powered off"
        case .signedOut: "Signed out"
        }
    }

    var symbol: String {
        switch self {
        case .connected: "checkmark.circle.fill"
        case .reconnecting, .restarting: "arrow.triangle.2.circlepath"
        case .offline: "wifi.exclamationmark"
        case .shuttingDown: "power"
        case .poweredOff: "powersleep"
        case .signedOut: "person.crop.circle.badge.xmark"
        }
    }
}
