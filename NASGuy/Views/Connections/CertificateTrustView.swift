import SwiftUI

/// Certificate decision. Shows every detail needed to verify the
/// certificate, requires a separate acknowledgment for a hostname mismatch,
/// and for a changed certificate shows both fingerprints side by side.
struct CertificateTrustView: View {
    @Bindable var flow: ConnectionFlow
    var prompt: CertificatePrompt
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                LineIcon(prompt.isChange ? "exclamationmark.octagon.fill" : "lock.trianglebadge.exclamationmark.fill")
                    .iconSize(30)
                    .foregroundStyle(prompt.isChange ? Palette.critical : Palette.warning)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(prompt.isChange ? "This NAS’s certificate has changed" : "Verify this NAS’s certificate")
                        .font(.ui(.title3))
                    Text(explanation)
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                DetailRow(label: "Requested host", value: prompt.info.requestedHost, selectable: true)
                DetailRow(label: "Subject", value: prompt.info.subject, selectable: true)
                DetailRow(label: "Issuer", value: prompt.info.issuer, selectable: true)
                DetailRow(label: "Valid from", value: prompt.info.validFrom.map { $0.formatted(date: .long, time: .shortened) })
                DetailRow(label: "Expires", value: prompt.info.validUntil.map { expiryText($0) })
                GridRow(alignment: .firstTextBaseline) {
                    Text("Name matches").foregroundStyle(.inkSecondary).gridColumnAlignment(.trailing)
                    Label(prompt.info.hostnameMatches ? "Yes" : "No — issued for a different name",
                          icon: prompt.info.hostnameMatches ? "checkmark.circle" : "xmark.octagon.fill")
                        .foregroundStyle(prompt.info.hostnameMatches ? AnyShapeStyle(.ink) : AnyShapeStyle(Palette.critical))
                }
                .font(.ui(.body))
                DetailRow(label: "Self-signed", value: prompt.info.isSelfSigned ? "Yes" : "No")
                if let previous = prompt.previousFingerprint {
                    fingerprintRow(label: "Trusted before", fingerprint: previous, emphasis: false)
                    fingerprintRow(label: "Presented now", fingerprint: prompt.info.sha256Fingerprint, emphasis: true)
                } else {
                    fingerprintRow(label: "SHA-256", fingerprint: prompt.info.sha256Fingerprint, emphasis: false)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.fill, in: RoundedRectangle(cornerRadius: Instrument.cardRadius, style: .continuous))
            // A container, so the ID doesn't replace the rows' own.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("certificate-details")

            Text("To check, sign in to DSM and open Control Panel › Security › Certificate, then compare the fingerprint. The trust applies only to this saved NAS.")
                .font(.ui(.body))
                .foregroundStyle(.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if !prompt.info.hostnameMatches || prompt.isHostMismatch {
                Toggle(isOn: $flow.hostnameMismatchAcknowledged) {
                    Text("I understand this certificate isn’t issued for “\(prompt.info.requestedHost)”")
                }
                .accessibilityIdentifier("acknowledge-mismatch")
            }

            HStack {
                Button("Back", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(prompt.isChange ? "Replace Trusted Certificate" : "Trust This Certificate", role: prompt.isChange ? .destructive : nil) {
                    flow.trustCertificate()
                }
                .buttonStyle(PillButtonStyle(kind: prompt.isChange ? .signal : .primary, height: 28))
                .disabled((!prompt.info.hostnameMatches || prompt.isHostMismatch) && !flow.hostnameMismatchAcknowledged)
                .accessibilityIdentifier("trust-certificate")
            }
        }
        .padding(20)
    }

    private var explanation: String {
        if prompt.isChange {
            return "NAS Guy trusted a different certificate for this NAS. This is expected after a certificate renewal, but it can also mean someone is intercepting the connection. Nothing has been sent."
        }
        if prompt.isHostMismatch && !prompt.info.isSelfSigned {
            return "The certificate is valid, but it’s issued for a different name than the one you entered. No password has been sent."
        }
        return "macOS doesn’t trust the certificate this NAS presented. Many NAS devices use their own certificates. No password has been sent."
    }

    private func expiryText(_ date: Date) -> String {
        let text = date.formatted(date: .long, time: .shortened)
        return date < .now ? "\(text) (expired)" : text
    }

    @ViewBuilder
    private func fingerprintRow(label: String, fingerprint: String, emphasis: Bool) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.inkSecondary).gridColumnAlignment(.trailing)
            VStack(alignment: .leading, spacing: 1) {
                ForEach(fingerprintLines(fingerprint), id: \.self) { line in
                    Text(line)
                }
            }
            .font(.mono(.subheadline))
            .foregroundStyle(emphasis ? AnyShapeStyle(Palette.critical) : AnyShapeStyle(.ink))
            .textSelection(.enabled)
            // Read as one value; selectable text would otherwise hide it.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(label) fingerprint \(fingerprint)")
        }
        .font(.ui(.body))
    }

    private func fingerprintLines(_ fingerprint: String) -> [String] {
        let bytes = fingerprint.split(separator: ":").map(String.init)
        return stride(from: 0, to: bytes.count, by: 16).map { bytes[$0..<min($0 + 16, bytes.count)].joined(separator: ":") }
    }
}
