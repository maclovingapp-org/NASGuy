import SwiftUI

/// Routes to the active section, or to an explicit connection state when
/// there is no usable connection. Never an unexplained spinner.
struct DetailView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Group {
            if store.connection != nil {
                sectionView
                    .overlay(alignment: .top) {
                        if case .offline(let presentation) = store.linkState {
                            ReconnectSurface(presentation: presentation)
                                .padding(.top, 10)
                        }
                    }
            } else {
                VStack(spacing: 0) {
                    TopBar {
                        BarTitle(title: store.activeProfile?.displayName ?? "NAS Guy", subtitle: store.linkState.title)
                        Spacer(minLength: 8)
                        BarGroup {
                            BarIconButton(title: "Reconnect to the NAS", symbol: "arrow.clockwise") { store.reconnectActive() }
                                .disabled(store.activeProfileID == nil || store.isCheckingConnection)
                        }
                    }
                    ConnectionStateView()
                }
            }
        }
    }

    @ViewBuilder
    private var sectionView: some View {
        switch store.section {
        case .files:
            if let files = store.files { FilesView(store: files) }
        case .downloads:
            if let downloads = store.downloads { DownloadsView(store: downloads) }
        case .system:
            if let system = store.system { SystemView(store: system) }
        }
    }
}

/// A small floating surface shown over (now stale) content when the NAS
/// stops responding; content stays visible, actions are disabled.
struct ReconnectSurface: View {
    @Environment(AppStore.self) private var store
    var presentation: ErrorPresentation

    var body: some View {
        HStack(spacing: 10) {
            LineIcon("wifi.exclamationmark")
                .foregroundStyle(Palette.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text(presentation.title).font(.ui(.body).weight(.medium))
                Text("Showing the last known state. Changes are paused.")
                    .font(.ui(.subheadline))
                    .foregroundStyle(.inkSecondary)
            }
            Button("Reconnect") { store.reconnectActive() }
                .buttonStyle(PillButtonStyle(kind: .primary, height: 28))
                .controlSize(.small)
                .accessibilityIdentifier("reconnect-button")
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .floatingSurface()
        .accessibilityElement(children: .contain)
    }
}
