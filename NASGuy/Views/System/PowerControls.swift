import SwiftUI

/// Restart and shutdown, kept apart at the bottom of the page and out of the
/// toolbar. Available only when the API and administrator permission were
/// verified at connection time.
struct PowerSection: View {
    @Bindable var store: SystemMonitorStore

    var body: some View {
        InstrumentSection("Power") {
            HStack(spacing: 12) {
                Text(store.capabilities.powerControls.isAvailable
                     ? "Restarting or shutting down interrupts transfers and services for everyone using \(store.nasName)."
                     : powerUnavailableText)
                    .foregroundStyle(Instrument.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if store.capabilities.powerControls.isAvailable {
                    HStack(spacing: 8) {
                        Button("Restart…") { store.isConfirmingRestart = true }
                            .accessibilityIdentifier("restart-button")
                        Button("Shut Down…", role: .destructive) { store.isConfirmingShutdown = true }
                            .accessibilityIdentifier("shutdown-button")
                    }
                    .fixedSize()
                    .disabled(!store.powerAvailable)
                }
            }
            .frame(minHeight: 40)
        }
    }

    private var powerUnavailableText: String {
        switch store.capabilities.powerControls {
        case .unavailable(.permissionDenied), .unavailable(.adminRequired):
            "Restart and shutdown need an administrator account. NAS Guy doesn’t offer them for this account."
        default:
            "This NAS doesn’t offer restart and shutdown to NAS Guy."
        }
    }
}

/// Restart confirmation: names the NAS, explains the disconnect, and needs a
/// deliberate final action. Cancel is the default.
struct RestartConfirmationSheet: View {
    @Bindable var store: SystemMonitorStore
    @Environment(AppStore.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                LineIcon("arrow.triangle.2.circlepath")
                    .iconSize(16)
                    .foregroundStyle(Instrument.ink)
                    .frame(width: 38, height: 38)
                    .background(Instrument.well, in: .rect(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Restart \(store.nasName)?").font(.instrumentHeading)
                    Text("\(store.nasName) will disconnect while it restarts. Uploads, downloads, and anyone else using it will be interrupted. NAS Guy will reconnect when it’s back, usually within a few minutes.")
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if app.transfers.hasActivity {
                        Label("Your active transfers will be cancelled.", icon: "exclamationmark.triangle.fill")
                            .foregroundStyle(Palette.warning)
                            .font(.ui(.body))
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { store.isConfirmingRestart = false }
                    .keyboardShortcut(.cancelAction)
                Button("Restart \(store.nasName)", role: .destructive) { store.restart() }
                    .buttonStyle(PillButtonStyle(kind: .signal, height: 28))
                    .disabled(store.powerInFlight != nil)
                    .accessibilityIdentifier("confirm-restart")
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

/// Shutdown needs a stronger confirmation: typing the NAS's name.
struct ShutdownConfirmationSheet: View {
    @Bindable var store: SystemMonitorStore
    @State private var typedName = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                LineIcon("power")
                    .iconSize(16)
                    .foregroundStyle(Instrument.ink)
                    .frame(width: 38, height: 38)
                    .background(Instrument.well, in: .rect(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Shut down \(store.nasName)?").font(.instrumentHeading)
                    Text("\(store.nasName) will turn off and stay off until someone powers it on. NAS Guy can’t turn it back on. Every service, transfer, and user connection will stop.")
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Type “\(store.nasName)” to confirm").font(.ui(.body).weight(.medium))
                TextField("NAS name", text: $typedName, prompt: Text(""))
                    .focused($focused)
                    .accessibilityIdentifier("shutdown-confirm-field")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { store.isConfirmingShutdown = false }
                    .keyboardShortcut(.cancelAction)
                Button("Shut Down \(store.nasName)", role: .destructive) { store.shutDown() }
                    .buttonStyle(PillButtonStyle(kind: .signal, height: 28))
                    .disabled(!matches || store.powerInFlight != nil)
                    .accessibilityIdentifier("confirm-shutdown")
            }
        }
        .padding(20)
        .frame(width: 480)
        .focusOnAppear($focused)
    }

    private var matches: Bool {
        typedName.trimmingCharacters(in: .whitespaces) == store.nasName.trimmingCharacters(in: .whitespaces)
    }
}
