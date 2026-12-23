import SwiftUI

/// Renders whichever step a connection flow is on. Shared by onboarding and
/// the Add Connection / reconnect sheet.
struct ConnectionFlowView: View {
    @Bindable var flow: ConnectionFlow
    var onCancel: (() -> Void)?
    var finishTitle = "Open NAS Guy"

    var body: some View {
        Group {
            switch flow.phase {
            case .form, .done:
                ConnectionFormView(flow: flow, onCancel: onCancel)
            case .working:
                ConnectionProgressView(flow: flow, onCancel: {
                    flow.returnToForm()
                })
            case .certificate(let prompt):
                CertificateTrustView(flow: flow, prompt: prompt, onCancel: { flow.returnToForm() })
            case .verification:
                VerificationCodeView(flow: flow)
            case .summary(let report), .tested(let report):
                CapabilitySummaryView(flow: flow, report: report, finishTitle: flow.phase == .tested(report) ? "Done" : finishTitle,
                                      onFinish: {
                                          if case .tested = flow.phase { onCancel?() } else { flow.finish() }
                                      })
            }
        }
        .motionAware(.smooth(duration: 0.25), value: phaseKey)
    }

    private var phaseKey: Int {
        switch flow.phase {
        case .form: 0
        case .working: 1
        case .certificate: 2
        case .verification: 3
        case .summary: 4
        case .tested: 5
        case .done: 6
        }
    }
}

/// The sheet used for Add Connection and interactive reconnects.
struct ConnectionSheet: View {
    @Environment(AppStore.self) private var store
    @Bindable var flow: ConnectionFlow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(title: title, message: subtitle, symbol: flow.isReconnect ? "arrow.triangle.2.circlepath" : "plus")
            .padding(.horizontal, 25)
            .padding(.top, 19)
            .padding(.bottom, 8)
            ConnectionFlowView(flow: flow, onCancel: { store.dismissSheetFlow() }, finishTitle: "Done")
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
        }
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var title: String {
        switch flow.purpose {
        case .add: "Add Connection"
        case .reconnect: "Reconnect to \(flow.existingProfile?.displayName ?? "NAS")"
        case .test: "Test Connection"
        case .onboarding: "Connect"
        }
    }

    private var subtitle: String {
        switch flow.purpose {
        case .reconnect: "NAS Guy needs a little more information to reconnect."
        case .test: "Checks the address, certificate, sign-in, and available features."
        default: "Add another Synology NAS. Only one is active at a time."
        }
    }
}
