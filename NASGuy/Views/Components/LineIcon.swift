import SwiftUI

/// An SF Symbol sized to sit beside text. Takes its color from the foreground
/// style and its size from `.iconSize(_:)`.
struct LineIcon: View {
    var name: String
    /// The size of the text the icon sits beside; nil takes the nearest `.iconSize(_:)`.
    var explicitSize: CGFloat?

    init(_ name: String, size: CGFloat? = nil) {
        self.name = name
        self.explicitSize = size
    }

    @Environment(\.iconSize) private var environmentSize
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        Image(systemName: name)
            .font(.system(size: (explicitSize ?? environmentSize) * scale))
            .accessibilityHidden(true)
    }
}

extension Label where Title == Text, Icon == LineIcon {
    /// A label whose icon follows `.iconSize(_:)`.
    @MainActor
    init(_ title: some StringProtocol, icon: String) {
        self.init { Text(title) } icon: { LineIcon(icon) }
    }
}

extension EnvironmentValues {
    /// The text size icons below this view are drawn to match.
    @Entry var iconSize: CGFloat = 13
}

extension View {
    /// Sets the size icons below this view are drawn to match, as `.font` does for text.
    func iconSize(_ size: CGFloat) -> some View { environment(\.iconSize, size) }
}
