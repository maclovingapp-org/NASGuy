import SwiftUI

/// The categories down the left of Settings.
enum SettingsCategory: String, CaseIterable, Identifiable {
    case general, connections, privacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .connections: "Connections"
        case .privacy: "Privacy & Diagnostics"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .connections: "server.rack"
        case .privacy: "hand.raised"
        }
    }
}

/// One setting that search can find and scroll to.
enum SettingsItem: String, CaseIterable, Identifiable {
    case appearance, reopenConnection, startLocation, foldersFirst
    case simultaneousTransfers, modificationDates, downloadFolder
    case confirmRemoval, byteUnits
    case savedConnections, password, trustedDevice, certificate
    case appData, transferHistory, logging, exportDiagnostics

    var id: String { rawValue }

    var category: SettingsCategory {
        switch self {
        case .appearance, .reopenConnection, .startLocation, .foldersFirst, .simultaneousTransfers, .modificationDates,
             .downloadFolder, .confirmRemoval, .byteUnits: .general
        case .savedConnections, .password, .trustedDevice, .certificate: .connections
        case .appData, .transferHistory, .logging, .exportDiagnostics: .privacy
        }
    }

    var title: String {
        switch self {
        case .appearance: "Appearance"
        case .reopenConnection: "Reopen last connection"
        case .startLocation: "Files opens at"
        case .foldersFirst: "Show folders before files"
        case .simultaneousTransfers: "Simultaneous transfers"
        case .modificationDates: "Keep modification dates"
        case .downloadFolder: "Download to"
        case .confirmRemoval: "Confirm before removing"
        case .byteUnits: "Byte units"
        case .savedConnections: "Saved connections"
        case .password: "Password"
        case .trustedDevice: "Trusted device"
        case .certificate: "Certificate"
        case .appData: "Application data"
        case .transferHistory: "Transfer history"
        case .logging: "Logging"
        case .exportDiagnostics: "Export diagnostics"
        }
    }

    /// Other words people might type.
    private var keywords: String {
        switch self {
        case .appearance: "light dark mode theme"
        case .reopenConnection: "launch startup start automatically"
        case .startLocation: "start folder location shared last"
        case .foldersFirst: "sort order list"
        case .simultaneousTransfers: "upload download parallel limit concurrent"
        case .modificationDates: "upload timestamp preserve file"
        case .downloadFolder: "destination location default save"
        case .confirmRemoval: "ask delete completed download tasks warning"
        case .byteUnits: "size decimal binary KB MB GB KiB MiB display"
        case .savedConnections: "NAS server add remove address port name username QuickConnect"
        case .password: "keychain forget sign in"
        case .trustedDevice: "two-factor 2FA verification code token"
        case .certificate: "security HTTPS SSL TLS pin fingerprint"
        case .appData: "finder reveal storage files"
        case .transferHistory: "clear uploads downloads log"
        case .logging: "diagnostics verbose debug level"
        case .exportDiagnostics: "report support redacted log"
        }
    }

    /// Settings whose name, page or keywords contain every word of `query`;
    /// matches in the name come first.
    static func matching(_ query: String) -> [SettingsItem] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let hits = allCases.filter { item in
            let text = "\(item.title) \(item.category.title) \(item.keywords)"
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
        let named = hits.filter { item in words.allSatisfy { item.title.localizedStandardContains($0) } }
        return named + hits.filter { !named.contains($0) }
    }
}

extension EnvironmentValues {
    /// The setting search just opened, marked for a moment on its page.
    @Entry var highlightedSetting: SettingsItem?
}

private struct SettingsAnchor: ViewModifier {
    var item: SettingsItem
    @Environment(\.highlightedSetting) private var highlighted

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Instrument.ink.opacity(highlighted == item ? 0.1 : 0))
                    // Out to the group's own inset, clear of its rounded corners.
                    .padding(.horizontal, -7)
            }
            .motionAware(.easeOut(duration: 0.3), value: highlighted)
            .id(item)
    }
}

/// Scrolls a Settings page to the setting search opened.
private struct SettingsScroller: ViewModifier {
    @Environment(\.highlightedSetting) private var highlighted

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of: highlighted, initial: true) { _, item in
                if let item { proxy.scrollTo(item, anchor: .center) }
            }
        }
    }
}

extension View {
    func settingsAnchor(_ item: SettingsItem) -> some View { modifier(SettingsAnchor(item: item)) }
    func scrollsToHighlightedSetting() -> some View { modifier(SettingsScroller()) }
}
