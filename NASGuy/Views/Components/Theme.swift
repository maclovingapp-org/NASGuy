import SwiftUI

/// Accessibility preferences combined with debug overrides, so custom
/// surfaces honor Reduce Transparency / Reduce Motion in both cases.
struct EffectiveAccessibility: Equatable {
    var reduceTransparency: Bool
    var reduceMotion: Bool
}

extension EnvironmentValues {
    @Entry var effectiveAccessibility = EffectiveAccessibility(reduceTransparency: false, reduceMotion: false)
}

/// Liquid Glass for the few controls that float over content (banners, the
/// reconnect notice). Opaque and outlined when transparency is reduced.
struct FloatingSurface: ViewModifier {
    @Environment(\.effectiveAccessibility) private var accessibility

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        if accessibility.reduceTransparency {
            content
                .background(Palette.surface, in: shape)
                .overlay(shape.strokeBorder(Palette.hairline))
                .shadow(color: Palette.shadow, radius: 6, y: 2)
        } else {
            content.glassEffect(.regular, in: shape)
        }
    }
}

extension View {
    func floatingSurface() -> some View { modifier(FloatingSurface()) }

    /// Animation that respects Reduce Motion (including the debug override).
    func motionAware<V: Equatable>(_ animation: Animation?, value: V) -> some View {
        modifier(MotionAwareAnimation(animation: animation, value: value))
    }
}

private struct MotionAwareAnimation<V: Equatable>: ViewModifier {
    var animation: Animation?
    var value: V
    @Environment(\.effectiveAccessibility) private var accessibility

    func body(content: Content) -> some View {
        content.animation(accessibility.reduceMotion ? nil : animation, value: value)
    }
}

// MARK: - Layout
//
// The window is one translucent surface (the sidebar and the margins) with one
// opaque, rounded container holding the section: its top bar and content.

enum Metrics {
    static let windowSize = CGSize(width: 1280, height: 800)
    static let windowMinSize = CGSize(width: 960, height: 600)
    static let sidebarWidth: CGFloat = 228
    /// Sidebar content starts below the window's traffic lights.
    static let trafficLightsInset: CGFloat = 46
    /// The translucent margin around the container.
    static let containerMargin: CGFloat = 12
    static let barControlHeight: CGFloat = 36
    static let panelWidth: CGFloat = 264
    /// Space between the container's edges and what sits in it.
    static let contentInset: CGFloat = 14
    /// Space between neighbouring cards and columns.
    static let cardGap: CGFloat = 12
}

extension View {
    /// The opaque, rounded container that holds a section.
    func sectionContainer() -> some View {
        let shape = RoundedRectangle(cornerRadius: Instrument.containerRadius, style: .continuous)
        return frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Instrument.card)
            .clipShape(shape)
            .background { shape.fill(Instrument.card).shadow(color: .black.opacity(0.02), radius: 5, y: 1) }
    }

    /// The details column beside the content, when it's shown. Its width is
    /// part of the layout, so it never covers the content's last column.
    func detailsPanel(isShown: Bool, onClose: (() -> Void)? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 0) {
            frame(maxWidth: .infinity, maxHeight: .infinity)
            if isShown { DetailsPanel(onClose: onClose) { content() } }
        }
    }
}

/// The inspector: an inset, flat, rounded panel of fixed width.
struct DetailsPanel<Content: View>: View {
    /// Shows a close button in the top-right corner when set.
    var onClose: (() -> Void)?
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(width: Metrics.panelWidth)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Instrument.panel)
            .clipShape(.rect(cornerRadius: Instrument.panelRadius, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if let onClose {
                    Button(action: onClose) { LineIcon("xmark") }
                        .buttonStyle(DotButtonStyle(size: 24))
                        .help("Close Details")
                        .accessibilityLabel("Close details")
                        .accessibilityIdentifier("details-close")
                        .padding(8)
                }
            }
            .padding(.leading, Metrics.cardGap)
            .padding([.trailing, .bottom], Metrics.contentInset)
    }
}

/// A titled group of facts in an inspector, ruled off from the one above.
struct InspectorSection<Content: View>: View {
    var title: String?
    /// Off for the first group of a card, which has nothing above it.
    var isRuled = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isRuled { Divider() }
            if let title { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What an inspector shows with nothing selected.
struct InspectorPlaceholder: View {
    var symbol: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 8) {
            LineIcon(symbol, size: 30).foregroundStyle(.inkTertiary)
            Text(title).font(.headline)
            Text(message)
                .foregroundStyle(.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
