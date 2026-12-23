import SwiftUI

/// Text buttons, each one a native macOS button: the accent one for the main
/// action, plain ones for the rest, and red for destructive actions.
struct PillButtonStyle: PrimitiveButtonStyle {
    enum Kind { case primary, secondary, danger, signal }
    var kind: Kind = .primary
    /// Heights from 34 pt up use the large control size.
    var height: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        Group {
            switch kind {
            case .primary: Button(configuration).buttonStyle(.borderedProminent)
            case .secondary: Button(configuration).buttonStyle(.bordered)
            case .danger: Button(configuration).buttonStyle(.bordered).foregroundStyle(Instrument.danger)
            case .signal: Button(configuration).buttonStyle(.borderedProminent).tint(Instrument.danger)
            }
        }
        .controlSize(height >= 34 ? .large : .regular)
    }
}

/// An icon button with no background until the pointer is over it.
struct DotButtonStyle: ButtonStyle {
    var size: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        HoverFill(isPressed: configuration.isPressed, radius: size / 2) {
            configuration.label
                .iconSize(size * 0.46)
                .frame(width: size, height: size)
        }
    }
}

/// The hover and pressed fill shared by the borderless button styles.
struct HoverFill<Content: View>: View {
    var isPressed: Bool
    var radius: CGFloat
    @ViewBuilder var content: Content
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        content
            .foregroundStyle(isEnabled ? Instrument.ink : Color(nsColor: .tertiaryLabelColor))
            .background(isPressed ? Instrument.pressed : (isHovered && isEnabled ? Instrument.well : .clear), in: .rect(cornerRadius: radius))
            .contentShape(.rect(cornerRadius: radius))
            .onHover { isHovered = $0 }
    }
}
