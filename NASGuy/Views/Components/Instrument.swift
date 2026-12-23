import AppKit
import SwiftUI

// MARK: - Look
//
// NAS Guy's look (owner decision, 2026-12-19): plain and native, like Finder.
// White in light mode, dark in dark mode, the system font, the user's accent
// color for what's chosen. No gradients, tints or decoration. Views ask for a
// role here or in `Palette`, never a literal.

enum Instrument {
    /// A neutral with a light and a dark value.
    private static func adaptive(_ light: CGFloat, _ dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(white: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light, alpha: 1)
        })
    }

    // Surfaces, back to front.
    /// The content container, dialogs and cards.
    static let card = Color(nsColor: .controlBackgroundColor)
    static let ground = Color(nsColor: .windowBackgroundColor)
    /// Quiet tiles and the inspector.
    static let panel = Color(nsColor: .quaternarySystemFill)
    /// Fields, tracks and hovered buttons.
    static let well = Color(nsColor: .quaternarySystemFill)
    static let pressed = Color(nsColor: .tertiarySystemFill)
    static let selectedRow = Color(nsColor: .quaternarySystemFill)

    // Text. Secondary text is a solid gray a little stronger than the system's
    // (owner decision, 2026-11-14: no text too weak to read).
    static let ink = Color(nsColor: .labelColor)
    static let ink2 = adaptive(0.38, 0.69)
    static let ink3 = adaptive(0.45, 0.6)

    /// What's chosen, progress, and the first series of a chart.
    static let accent = Color(nsColor: .controlAccentColor)
    /// The second series beside the accent.
    static let second = Color(nsColor: .systemGreen)
    static let danger = Color(nsColor: .systemRed)

    // Radii.
    static let containerRadius: CGFloat = 12
    static let panelRadius: CGFloat = 18
    static let cardRadius: CGFloat = 10
    static let tileRadius: CGFloat = 8
    static let rowRadius: CGFloat = 8
}

// MARK: - Type
//
// The system font in four sizes: 22 (big numbers), 15 (titles), 13 (almost
// everything) and 11 (secondary text).

extension Font {
    static func ui(_ style: Font.TextStyle) -> Font {
        switch style {
        case .largeTitle, .title: .title.weight(.semibold)
        case .title2, .title3: .title3.weight(.semibold)
        case .headline: .headline
        case .body: .body
        default: .subheadline
        }
    }

    /// Numbers and addresses: the same font with digits of equal width.
    static func mono(_ style: Font.TextStyle) -> Font { ui(style).monospacedDigit() }

    static let instrumentLabel = Font.subheadline
    static let instrumentTitle = Font.ui(.title)
    static let instrumentHeading = Font.ui(.title3)
}

/// A small label in the secondary color.
struct InstrumentLabel: View {
    var text: String
    var color: Color = Instrument.ink2

    init(_ text: String, color: Color = Instrument.ink2) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.instrumentLabel)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

extension View {
    /// Column names and captions over a value.
    func instrumentCaps() -> some View { font(.instrumentLabel) }

    /// A flat card: a quiet fill, no border or shadow.
    func instrumentCard(_ fill: Color = Instrument.panel, radius: CGFloat = Instrument.cardRadius) -> some View {
        background(fill, in: .rect(cornerRadius: radius))
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

/// A round-ended bar filled up to `fraction`.
struct TickMeter: View {
    var fraction: Double?
    var fill: Color = Instrument.accent
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            let value = (fraction ?? 0).clamped(to: 0...1)
            ZStack(alignment: .leading) {
                Capsule().fill(Instrument.pressed)
                if value > 0 { Capsule().fill(fill).frame(width: max(height, proxy.size.width * value)) }
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("Used")
        .accessibilityValue(fraction.map { Format.percent($0) } ?? "Unknown")
    }
}
