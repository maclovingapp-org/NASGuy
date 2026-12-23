import SwiftUI

/// The active NAS. Clicking opens a menu to switch NAS, reconnect, sign out, or
/// add a connection.
struct ConnectionSwitcher: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @State private var alert: InstrumentAlert?

    var body: some View {
        InstrumentMenu(items: menuItems) {
            HStack(spacing: 8) {
                LineIcon("externaldrive.connected.to.line.below.fill", size: 18)
                    .foregroundStyle(Instrument.ink2)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 0) {
                    Text(store.activeProfile?.displayName ?? "No NAS").font(.headline).lineLimit(1)
                    HStack(spacing: 5) {
                        StatusDot(color: store.linkState.sidebarColor, size: 7)
                        ConnectionStatusLine()
                    }
                }
                Spacer(minLength: 2)
                LineIcon("chevron.up.chevron.down", size: 10).foregroundStyle(.inkSecondary)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .instrumentAlert($alert)
        .accessibilityLabel("Active NAS: \(store.activeProfile?.displayName ?? "none"), \(store.linkState.title)")
        .accessibilityHint("Opens a menu to switch or manage connections")
        .accessibilityIdentifier("connection-switcher")
    }

    private func menuItems() -> [InstrumentMenuItem] {
        var items: [InstrumentMenuItem] = store.connections.profiles.map { profile in
            .choice(profile.displayName, checked: profile.id == store.activeProfileID) { store.switchTo(profileID: profile.id) }
        }
        items.append(.divider)
        if store.connection != nil {
            items.append(.button("Sign Out") { store.signOut() })
        } else if store.activeProfileID != nil {
            items.append(.button("Reconnect") { store.reconnectActive() })
        }
        if let profile = store.activeProfile, !profile.username.isEmpty {
            items.append(.button("Forget This User…") { alert = forgetAlert })
        }
        items.append(.button("Add Connection…") { store.presentAddConnection() })
        items.append(.button("Manage Connections…") { openSettings() })
        return items
    }

    private var forgetAlert: InstrumentAlert {
        InstrumentAlert(title: "Forget “\(store.activeProfile?.username ?? "")” on \(store.activeProfile?.displayName ?? "this NAS")?",
                        message: "NAS Guy signs out and removes the saved username, password, and trusted-device token from your Keychain. The NAS stays in your list so you can sign in with another account.",
                        actions: [.cancel(), .destructive("Forget User") {
                            if let id = store.activeProfileID { store.forgetUser(profileID: id) }
                        }])
    }
}

/// One line of connection state under the NAS's name.
struct ConnectionStatusLine: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Text(fullText)
            .font(.subheadline)
            .foregroundStyle(.inkSecondary)
            .lineLimit(1)
            .help(store.connection?.route.candidate.route.explanation ?? store.linkState.title)
            .accessibilityIdentifier("connection-status")
    }

    private var fullText: String {
        if let route = store.connection?.route.candidate.route, store.linkState == .connected {
            return "\(statusText), \(route.title)"
        }
        return statusText
    }

    private var statusText: String {
        if store.isCheckingConnection { return "Checking…" }
        if store.linkState == .connected, store.connection?.capabilities.isAdministrator == false,
           store.connection?.capabilities.systemMonitoring != .available {
            return "Limited access"
        }
        return store.linkState.title
    }
}
