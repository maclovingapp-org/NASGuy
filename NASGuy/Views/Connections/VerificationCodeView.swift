import SwiftUI

/// Inline two-factor step. The connection form (including the password) is
/// preserved; the user can go back without losing it.
struct VerificationCodeView: View {
    @Bindable var flow: ConnectionFlow
    @FocusState private var codeFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                LineIcon("lock.shield.fill")
                    .iconSize(30)
                    .foregroundStyle(Palette.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Enter your verification code")
                        .font(.ui(.title3))
                    Text("\(flow.draft.username) uses two-factor authentication. Enter the 6-digit code from your authenticator app.")
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            TextField("Verification code", text: $flow.verificationCode, prompt: Text("6-digit code").font(.ui(.body)))
                .textContentType(.oneTimeCode)
                .font(.mono(.title).weight(.medium))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 220)
                .frame(maxWidth: .infinity)
                .focused($codeFocused)
                .onSubmit { flow.submitVerificationCode() }
                .onChange(of: flow.verificationCode) { _, value in
                    let digits = String(value.filter(\.isNumber).prefix(8))
                    if digits != value { flow.verificationCode = digits }
                }
                .accessibilityIdentifier("otp-field")

            if let error = flow.verificationError {
                Label(error, icon: "exclamationmark.triangle.fill")
                    .font(.ui(.body))
                    .foregroundStyle(Palette.critical)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("otp-error")
            }

            Toggle(isOn: $flow.draft.trustThisMac) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Trust this Mac")
                    Text("DSM remembers this Mac so future sign-ins skip the code. You can remove this later in Settings.")
                        .font(.ui(.callout))
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityIdentifier("otp-trust-this-mac")

            HStack {
                Button("Back") { flow.returnToForm() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("otp-back")
                Spacer()
                Button {
                    flow.submitVerificationCode()
                } label: {
                    Text("Verify").frame(minWidth: 80)
                }
                .buttonStyle(PillButtonStyle(kind: .primary, height: 28))
                .keyboardShortcut(.defaultAction)
                .disabled(flow.verificationCode.count < 6)
                .accessibilityIdentifier("otp-verify")
            }
        }
        .padding(20)
        .focusOnAppear($codeFocused)
    }
}
