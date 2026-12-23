import Foundation

/// Why a feature can't be used with the connected NAS and account.
enum UnavailableReason: Sendable, Equatable {
    case packageNotInstalled(String)
    case apiMissing
    case unsupportedVersion
    case adminRequired
    case permissionDenied
    case notVerified
    case failed(ErrorPresentation)

    var summary: String {
        switch self {
        case .packageNotInstalled(let name): "\(name) is not installed"
        case .apiMissing: "Not offered by this NAS"
        case .unsupportedVersion: "Unsupported DSM version"
        case .adminRequired: "Administrator permission required"
        case .permissionDenied: "Unavailable for this account"
        case .notVerified: "Couldn’t be verified"
        case .failed(let presentation): presentation.title
        }
    }
}

/// Availability of one product area, decided at connection time and shown
/// honestly in the capability summary and throughout the UI.
enum FeatureAvailability: Sendable, Equatable {
    case available
    case limited(String)
    case unavailable(UnavailableReason)

    var isAvailable: Bool {
        switch self {
        case .available, .limited: true
        case .unavailable: false
        }
    }

    var summary: String {
        switch self {
        case .available: "Available"
        case .limited(let note): note
        case .unavailable(let reason): reason.summary
        }
    }
}

/// Negotiated API versions and feature availability for the active session.
struct CapabilityReport: Sendable, Equatable {
    var files: FeatureAvailability
    var downloads: FeatureAvailability
    var systemMonitoring: FeatureAvailability
    var storage: FeatureAvailability
    var powerControls: FeatureAvailability
    /// True when the account could read administrator-level system information.
    var isAdministrator: Bool
    /// Negotiated versions keyed by API name (diagnostics only).
    var negotiatedVersions: [String: Int]
    var dsmVersion: String?

    static let unknown = CapabilityReport(
        files: .unavailable(.notVerified),
        downloads: .unavailable(.notVerified),
        systemMonitoring: .unavailable(.notVerified),
        storage: .unavailable(.notVerified),
        powerControls: .unavailable(.notVerified),
        isAdministrator: false,
        negotiatedVersions: [:],
        dsmVersion: nil
    )

    /// Whether anything useful remains; if not, the connection isn't worth keeping.
    var hasUsefulFeature: Bool {
        files.isAvailable || downloads.isAvailable || systemMonitoring.isAvailable || storage.isAvailable
    }

    var rows: [(title: String, availability: FeatureAvailability)] {
        [
            ("Files", files),
            ("Downloads", downloads),
            ("System monitoring", systemMonitoring),
            ("Storage health", storage),
            ("Power controls", powerControls),
        ]
    }
}
