import SwiftUI

/// A transient, non-modal message for recoverable operational problems.
/// Only one is shown at a time; it stays long enough to read and can be
/// dismissed with the keyboard.
struct BannerView: View {
    var banner: Banner
    var onAction: (Banner.Action) -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            LineIcon(symbol)
                .foregroundStyle(color)
                .iconSize(13)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(banner.title)
                    .font(.ui(.body).weight(.medium))
                if let message = banner.message {
                    Text(message)
                        .font(.ui(.body))
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: 420, alignment: .leading)
            if let action = banner.action, action != .dismiss {
                Button(actionTitle(action)) { onAction(action) }
                    .controlSize(.small)
            }
            Button {
                onDismiss()
            } label: {
                LineIcon("xmark")
                    .iconSize(11)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.inkSecondary)
            .instrumentHelp("Dismiss")
            .accessibilityLabel("Dismiss message")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .floatingSurface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(banner.title). \(banner.message ?? "")")
        .accessibilityIdentifier("banner")
    }

    private var symbol: String {
        switch banner.style {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch banner.style {
        case .info: Palette.inkSecondary
        case .success: Palette.success
        case .warning: Palette.warning
        case .error: Palette.critical
        }
    }

    private func actionTitle(_ action: Banner.Action) -> String {
        switch action {
        case .reconnect: "Reconnect"
        case .showTransfers: "Show Transfers"
        case .dismiss: "OK"
        }
    }
}
