import SwiftUI

/// Connection form: method, address, port, credentials, and options.
/// HTTPS is the default; plain HTTP is hidden under Advanced, marked unsafe,
/// limited to local addresses, and requires explicit consent.
struct ConnectionFormView: View {
    @Bindable var flow: ConnectionFlow
    var onCancel: (() -> Void)?
    @FocusState private var focused: ConnectionDraft.Field?
    @State private var showsAdvanced = false
    @State private var alert: InstrumentAlert?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                InstrumentSection {
                    InstrumentRow("Connect using") {
                        InstrumentSegments(options: ConnectionMethod.allCases.map { ($0, $0.shortTitle) }, selection: $flow.draft.method)
                            .fixedSize()
                            .accessibilityIdentifier("method-picker")
                    }
                    .onChange(of: flow.draft.method) { _, method in
                        if method == .quickConnect { flow.draft.allowInsecureHTTP = false }
                        flow.fieldIssues[.address] = nil
                    }
                    InstrumentRowDivider()
                    fieldRow(flow.draft.method.addressLabel, issue: .address) {
                        TextField(flow.draft.method.addressLabel, text: $flow.draft.address,
                                  prompt: Text(flow.draft.method.addressPlaceholder))
                            .labelsHidden()
                            .textContentType(.URL)
                            .autocorrectionDisabled()
                            .focused($focused, equals: .address)
                            .accessibilityIdentifier("address-field")
                    }
                    if flow.draft.method.usesPort {
                        InstrumentRowDivider()
                        fieldRow(flow.draft.allowInsecureHTTP ? "HTTP port" : "HTTPS port", issue: .port, width: 100) {
                            TextField("Port", value: $flow.draft.port, format: .number.grouping(.never))
                                .labelsHidden()
                                .monospacedDigit()
                                .focused($focused, equals: .port)
                                .accessibilityIdentifier("port-field")
                        }
                    }
                    InstrumentRowDivider()
                    fieldRow("Name", issue: nil) {
                        TextField("Name", text: $flow.draft.displayName, prompt: Text("Optional, e.g. Studio NAS"))
                            .labelsHidden()
                            .focused($focused, equals: .name)
                            .accessibilityIdentifier("name-field")
                    }
                }
                // Explanations sit under the group, left-aligned.
                if flow.draft.method == .quickConnect {
                    Label {
                        Text("NAS Guy asks Synology’s QuickConnect service where your NAS is, then connects directly whenever it can. On your local network, your files never pass through Synology’s servers.")
                    } icon: {
                        LineIcon("point.3.connected.trianglepath.dotted")
                    }
                    .font(.ui(.callout))
                    .foregroundStyle(.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.top, -6)
                }

                InstrumentSection("DSM Account") {
                    fieldRow("Username", issue: .username) {
                        TextField("Username", text: $flow.draft.username, prompt: Text("DSM username"))
                            .labelsHidden()
                            .textContentType(.username)
                            .autocorrectionDisabled()
                            .focused($focused, equals: .username)
                            .accessibilityIdentifier("username-field")
                    }
                    InstrumentRowDivider()
                    fieldRow("Password", issue: .password) {
                        SecureField("Password", text: $flow.draft.password,
                                    prompt: Text(flow.hasSavedPassword ? "Saved, leave blank to reuse" : "Required"))
                            .labelsHidden()
                            .textContentType(.password)
                            .focused($focused, equals: .password)
                            .onSubmit { flow.connect() }
                            .accessibilityIdentifier("password-field")
                    }
                    InstrumentRowDivider()
                    Toggle("Remember password in Keychain", isOn: $flow.draft.rememberPassword)
                        .padding(.vertical, 6)
                        .accessibilityIdentifier("remember-password")
                    InstrumentRowDivider()
                    Toggle(isOn: $flow.draft.trustThisMac) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Trust this Mac")
                            Text("If your account uses two-factor authentication, DSM can skip the verification code on this Mac next time.")
                                .font(.ui(.callout))
                                .foregroundStyle(.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("trust-this-mac")
                }

                if flow.draft.method != .quickConnect {
                    DisclosureGroup("Advanced", isExpanded: $showsAdvanced) {
                        InstrumentSection {
                            Toggle(isOn: $flow.draft.allowInsecureHTTP) {
                                Label {
                                    Text("Use unencrypted HTTP on a trusted local network")
                                } icon: {
                                    LineIcon("exclamationmark.shield").foregroundStyle(Palette.critical)
                                }
                            }
                            .padding(.vertical, 6)
                            .onChange(of: flow.draft.allowInsecureHTTP) { _, enabled in
                                if enabled, flow.draft.port == NASProfile.defaultHTTPSPort { flow.draft.port = NASProfile.defaultHTTPPort }
                                if !enabled, flow.draft.port == NASProfile.defaultHTTPPort { flow.draft.port = NASProfile.defaultHTTPSPort }
                                if !enabled { flow.draft.acknowledgedInsecureHTTP = false }
                            }
                            .accessibilityIdentifier("allow-http")
                            if flow.draft.allowInsecureHTTP {
                                InstrumentRowDivider()
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Unsafe: your password, session, and files travel without encryption. Anyone on the network could read them. Use only on a network you fully trust.")
                                        .font(.ui(.callout))
                                        .foregroundStyle(Palette.critical)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Toggle("I understand and want to use HTTP for this connection", isOn: $flow.draft.acknowledgedInsecureHTTP)
                                        .accessibilityIdentifier("acknowledge-http")
                                    fieldIssue(.insecure)
                                }
                                .padding(.vertical, 6)
                            }
                        }
                    }
                    .padding(.leading, 4)
                }
            }
            .padding(.horizontal, 17)
            .padding(.vertical, 12)

            if let error = flow.formError {
                InlineError(presentation: error)
                    .padding(.horizontal, 17)
                    .padding(.bottom, 8)
            }

            HStack {
                if let onCancel {
                    Button("Cancel", role: .cancel) {
                        flow.cancel()
                        onCancel()
                    }
                    .buttonStyle(PillButtonStyle(kind: .secondary, height: 28))
                    .keyboardShortcut(.cancelAction)
                }
                if flow.canForgetUser {
                    Button("Forget This User…", role: .destructive) { alert = forgetAlert }
                        .buttonStyle(PillButtonStyle(kind: .danger, height: 28))
                        .padding(.leading, 6)
                        .instrumentHelp("Remove the saved username, password, and trusted-device token for this NAS")
                        .accessibilityIdentifier("forget-user")
                }
                Spacer()
                Button {
                    flow.connect()
                } label: {
                    Text(flow.draft.isExisting ? "Reconnect" : "Connect").frame(minWidth: 80)
                }
                .buttonStyle(PillButtonStyle(kind: .primary, height: 28))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("connect-button")
            }
            // The groups' edges above.
            .padding(.horizontal, 17)
            .padding(.bottom, 8)
        }
        .onAppear { if flow.draft.allowInsecureHTTP { showsAdvanced = true } }
        .task {
            // After the form (often in a dialog) is in its window.
            try? await Task.sleep(for: .milliseconds(80))
            if flow.draft.address.isEmpty { focused = .address }
            else if flow.draft.password.isEmpty { focused = .password }
        }
        .instrumentAlert($alert)
        .onChange(of: flow.fieldIssues) { _, issues in
            if let first = [ConnectionDraft.Field.address, .port, .username, .password].first(where: { issues[$0] != nil }) {
                focused = first
            }
            if issues[.insecure] != nil { showsAdvanced = true }
        }
    }

    private var forgetAlert: InstrumentAlert {
        InstrumentAlert(title: "Forget \(flow.draft.username.isEmpty ? "this user" : "“\(flow.draft.username)”")?",
                        message: "NAS Guy removes the saved username, password, and trusted-device token for this NAS from your Keychain. The NAS stays in your list so you can sign in with another account.",
                        actions: [.cancel(), .destructive("Forget User") {
                            flow.forgetUser()
                            focused = .username
                        }])
    }

    /// A labeled field with its error underneath, the field on the right.
    private func fieldRow<Field: View>(_ title: String, issue: ConnectionDraft.Field?, width: CGFloat = 300,
                                       @ViewBuilder field: () -> Field) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
            Spacer(minLength: 12)
            VStack(alignment: .leading, spacing: 4) {
                field()
                if let issue { fieldIssue(issue) }
            }
            .frame(width: width)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func fieldIssue(_ field: ConnectionDraft.Field) -> some View {
        if let message = flow.fieldIssues[field] {
            Text(message)
                .font(.ui(.subheadline))
                .foregroundStyle(Palette.critical)
                .accessibilityLabel("Error: \(message)")
        }
    }
}

/// Inline error for forms: title, explanation, and recovery.
struct InlineError: View {
    var presentation: ErrorPresentation

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            LineIcon("exclamationmark.triangle.fill")
                .foregroundStyle(Palette.critical)
            VStack(alignment: .leading, spacing: 2) {
                Text(presentation.title).font(.ui(.body).weight(.medium))
                Text([presentation.message, presentation.recovery].compactMap { $0 }.joined(separator: " "))
                    .font(.ui(.body))
                    .foregroundStyle(.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.wash(Palette.critical), in: RoundedRectangle(cornerRadius: Instrument.tileRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("form-error")
    }
}
