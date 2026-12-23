import SwiftUI

/// Full-content states when no connection is usable: checking, offline,
/// restarting, shutting down, powered off, signed out. Each explains what's
/// happening and offers the relevant recovery.
struct ConnectionStateView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            switch store.linkState {
            case .reconnecting:
                StateMessage(symbol: "antenna.radiowaves.left.and.right", tint: Palette.accent, showsProgress: true,
                             title: "NAS Guy is checking the connection…",
                             message: "Reaching \(store.activeProfile?.displayName ?? "your NAS") and signing in.") {
                    Button("Stop") { store.stopReconnectAttempts() }
                }
            case .offline(let presentation):
                StateMessage(symbol: "wifi.exclamationmark", tint: Palette.warning, title: presentation.title,
                             message: [presentation.message, presentation.recovery].compactMap { $0 }.joined(separator: " ")) {
                    Button("Reconnect") { store.reconnectActive() }
                        .buttonStyle(PillButtonStyle(kind: .primary, height: 28))
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("offline-reconnect")
                    if let id = store.activeProfileID {
                        Button("Edit Connection…") { store.presentReconnectFlow(profileID: id) }
                    }
                    otherProfilesMenu
                }
            case .restarting(let attempt):
                StateMessage(symbol: "arrow.triangle.2.circlepath", tint: Palette.warning, showsProgress: true,
                             title: "\(store.activeProfile?.displayName ?? "The NAS") is restarting",
                             message: attempt == 0
                                ? "This usually takes a few minutes. NAS Guy will reconnect when it’s back."
                                : "Waiting for the NAS to come back (attempt \(attempt)). This usually takes a few minutes.") {
                    Button("Stop Trying") { store.stopReconnectAttempts() }
                }
            case .shuttingDown:
                StateMessage(symbol: "power", tint: Palette.warning, showsProgress: true,
                             title: "\(store.activeProfile?.displayName ?? "The NAS") is shutting down",
                             message: "The connection will close shortly. This is expected.") { EmptyView() }
            case .poweredOff:
                StateMessage(symbol: "powersleep", tint: Palette.inkSecondary,
                             title: "\(store.activeProfile?.displayName ?? "The NAS") is powered off",
                             message: "Turn the NAS on, then reconnect.") {
                    Button("Reconnect") { store.reconnectActive() }
                    otherProfilesMenu
                }
            case .signedOut, .connected:
                StateMessage(symbol: "server.rack", tint: Palette.accent,
                             title: store.activeProfile.map { "Not connected to \($0.displayName)" } ?? "Not connected",
                             message: "Connect to manage files, downloads, and system status.") {
                    if store.activeProfileID != nil {
                        Button("Connect") { store.reconnectActive() }
                            .buttonStyle(PillButtonStyle(kind: .primary, height: 28))
                            .keyboardShortcut(.defaultAction)
                    }
                    otherProfilesMenu
                    Button("Add Connection…") { store.presentAddConnection() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(store.activeProfile?.displayName ?? "NAS Guy")
    }

    @ViewBuilder
    private var otherProfilesMenu: some View {
        let others = store.connections.profiles.filter { $0.id != store.activeProfileID }
        if !others.isEmpty {
            InstrumentMenu {
                others.map { profile in .button(profile.displayName) { store.switchTo(profileID: profile.id) } }
            } label: {
                HStack(spacing: 6) {
                    Text("Connect to Another NAS")
                    LineIcon("chevron.down").iconSize(9)
                }
            }
            .fixedSize()
        }
    }
}

/// Icon, headline, explanation, and actions — the shared empty/state layout.
struct StateMessage<Actions: View>: View {
    var symbol: String
    var tint: Color
    var showsProgress = false
    var title: String
    var message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            LineIcon(symbol)
                .iconSize(20)
                .foregroundStyle(tint)
                // The same gray square as the other empty states.
                .frame(width: 52, height: 52)
                .background(Instrument.well, in: .rect(cornerRadius: 18))
                .accessibilityHidden(true)
            Text(title)
                .font(.instrumentHeading)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.ui(.body))
                .foregroundStyle(.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            if showsProgress {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("In progress")
            }
            HStack(spacing: 10) { actions }
                .padding(.top, 4)
        }
        .padding(27)
        .accessibilityElement(children: .contain)
    }
}
