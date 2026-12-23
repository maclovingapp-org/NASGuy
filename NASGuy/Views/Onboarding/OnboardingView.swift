import SwiftUI

/// First-run connection screen in the main window, after the shared welcome
/// pages (`WelcomePages`): the real connection flow and nothing else.
struct OnboardingView: View {
    @Environment(AppStore.self) private var store
    @Bindable var flow: ConnectionFlow

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        // The progress view carries its own centered heading.
                        if flow.phase != .working {
                            Text(heading)
                                .font(.title)
                                .padding(.horizontal, 28)
                                .accessibilityAddTraits(.isHeader)
                            Text(subheading)
                                .foregroundStyle(.inkSecondary)
                                .padding(.horizontal, 28)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ConnectionFlowView(flow: flow)
                            .padding(.horizontal, 8)
                        Text("NAS Guy is an independent app, not affiliated with or endorsed by Synology Inc.")
                            .font(.instrumentLabel)
                            .foregroundStyle(Instrument.ink2)
                            .padding(.horizontal, 28)
                            .padding(.top, 12)
                    }
                    .frame(maxWidth: 580, alignment: .leading)
                    .padding(.vertical, 40)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(Instrument.card)
        }
        .ignoresSafeArea(edges: .top)
        // The panel already names the app; don't repeat it in the title bar.
        .toolbar(removing: .title)
        .font(.ui(.body))
        .accessibilityIdentifier("onboarding")
    }

    private var heading: String {
        switch flow.phase {
        case .summary: "You’re connected"
        case .certificate: "One quick check"
        case .verification: "Two-factor authentication"
        default: "Connect your NAS"
        }
    }

    private var subheading: String {
        switch flow.phase {
        case .summary: "Here’s what NAS Guy can do with this account."
        case .certificate: "Your NAS uses a certificate macOS doesn’t know yet."
        case .verification: "Your password was accepted."
        default: "Use the address you use for DSM, a DDNS name, or a QuickConnect ID."
        }
    }
}
