import Foundation

/// How the user reaches a NAS.
enum ConnectionMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    /// A hostname or IP address, typically on the local network.
    case direct
    /// A Synology DDNS name (`name.synology.me`) or the user's own domain.
    case ddns
    /// A Synology QuickConnect ID resolved through Synology's directory.
    case quickConnect

    var id: String { rawValue }

    var title: String {
        switch self {
        case .direct: "Hostname or IP Address"
        case .ddns: "DDNS or Custom Domain"
        case .quickConnect: "QuickConnect ID"
        }
    }

    var shortTitle: String {
        switch self {
        case .direct: "Direct"
        case .ddns: "Domain"
        case .quickConnect: "QuickConnect"
        }
    }

    var addressLabel: String {
        switch self {
        case .direct: "Address"
        case .ddns: "Domain"
        case .quickConnect: "QuickConnect ID"
        }
    }

    var addressPlaceholder: String {
        switch self {
        case .direct: "192.168.1.20 or diskstation.local"
        case .ddns: "example.synology.me"
        case .quickConnect: "your-quickconnect-id"
        }
    }

    var symbol: String {
        switch self {
        case .direct: "network"
        case .ddns: "globe"
        case .quickConnect: "point.3.connected.trianglepath.dotted"
        }
    }

    /// QuickConnect chooses ports itself; direct methods use the HTTPS port field.
    var usesPort: Bool { self != .quickConnect }
}
