import SwiftUI

/// A small colored dot that is never the only carrier of meaning: it always
/// comes with an accessibility label and usually visible text.
struct StatusDot: View {
    var color: Color
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(Palette.hairline.opacity(0.5), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// Health as icon + text + color.
struct HealthLabel: View {
    var state: HealthState
    var text: String?
    var font: Font = .ui(.body)

    var body: some View {
        Label {
            Text(text ?? state.title)
        } icon: {
            LineIcon(state.symbol)
                .foregroundStyle(state.color)
        }
        .font(font)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Health: \(text ?? state.title)")
    }
}

/// Route badge ("Local", "Direct remote", "QuickConnect relay").
struct RouteBadge: View {
    var route: ConnectionRoute

    var body: some View {
        Label(route.title, icon: route.symbol)
            .font(.ui(.subheadline))
            .foregroundStyle(.inkSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Palette.fill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .instrumentHelp(route.explanation)
            .accessibilityLabel("Connection route: \(route.title)")
    }
}

/// Capacity for volumes and pools, as a bar.
struct CapacityBar: View {
    var fraction: Double?
    var health: HealthState = .healthy
    var height: CGFloat = 6
    /// Volumes warn as they fill; pool allocation near 100% is normal.
    var warnsWhenFull = true

    var body: some View {
        TickMeter(fraction: fraction, fill: fillColor, height: height)
            .accessibilityLabel("Used capacity")
    }

    private var fillColor: Color {
        guard let fraction else { return Instrument.ink3 }
        guard warnsWhenFull else { return health == .healthy || health == .unknown ? Instrument.ink2 : health.color }
        if fraction >= 0.95 { return Palette.critical }
        if fraction >= 0.85 { return Palette.warning }
        return health == .healthy || health == .unknown ? Instrument.accent : health.color
    }
}

/// Compact progress for table cells, always paired with a percentage.
struct ProgressCell: View {
    var fraction: Double?
    var tint: Color = Palette.accent
    var showsPercent = true

    var body: some View {
        HStack(spacing: 8) {
            if let fraction {
                TickMeter(fraction: min(max(fraction, 0), 1), fill: tint, height: 6)
                    .frame(minWidth: 50)
                if showsPercent {
                    Text(Format.percent(fraction))
                        .font(.mono(.callout))
                        .foregroundStyle(.inkSecondary)
                        .frame(width: 38, alignment: .trailing)
                }
            } else {
                TickMeter(fraction: nil)
                    .frame(minWidth: 50)
                if showsPercent {
                    Text("--").foregroundStyle(.inkTertiary).frame(width: 38, alignment: .trailing)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress")
        .accessibilityValue(fraction.map { Format.percent($0) } ?? "In progress, amount unknown")
    }
}

/// Key–value row used in inspectors and certificate details.
struct DetailRow: View {
    var label: String
    var value: String?
    var monospaced = false
    var selectable = false

    var body: some View {
        if let value, !value.isEmpty {
            GridRow(alignment: .firstTextBaseline) {
                Text(label)
                    .foregroundStyle(.inkSecondary)
                    .gridColumnAlignment(.leading)
                valueText(value)
                    .multilineTextAlignment(.trailing)
                    .gridColumnAlignment(.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.ui(.body))
        }
    }

    @ViewBuilder
    private func valueText(_ value: String) -> some View {
        let text = Text(value)
            .font(monospaced ? .mono(.body) : .ui(.body))
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
        if selectable { text.textSelection(.enabled) } else { text }
    }
}

/// Section heading used on the System dashboard and inspectors.
struct SectionHeading: View {
    var title: String
    var systemImage: String?
    var trailing: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.ui(.title3))
            Spacer()
            if let trailing {
                InstrumentLabel(trailing)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A byte count split into its number and unit, for a big readout.
struct DisplayBytes {
    var number: String
    var unit: String

    init(_ bytes: Int64?) {
        guard let bytes else { number = "—"; unit = ""; return }
        let text = Format.bytes(bytes)
        if let space = text.lastIndex(where: { $0 == " " || $0 == "\u{00A0}" }) {
            number = String(text[..<space])
            unit = String(text[text.index(after: space)...])
        } else {
            number = text
            unit = ""
        }
    }
}

/// The app's own icon, used in onboarding and About.
struct AppIconImage: View {
    var size: CGFloat

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

#if DEBUG
/// Visible marker so fixture data can never be mistaken for a real NAS.
struct FixtureModeBadge: View {
    var mode: FixtureMode

    /// `-NASGuyListing YES`: screenshots for the website, without this marker and
    /// with made-up download names.
    static var isListing: Bool { UserDefaults.standard.bool(forKey: "NASGuyListing") }

    var body: some View {
        if !Self.isListing { badge }
    }

    private var badge: some View {
        Label("Fixture: \(mode.rawValue)", icon: "testtube.2")
            .font(.ui(.subheadline).weight(.medium))
            .foregroundStyle(Palette.warning)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Palette.wash(Palette.warning), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .accessibilityLabel("Fixture mode \(mode.rawValue). Sample data, not a real NAS.")
            .accessibilityIdentifier("fixture-badge")
    }
}
#endif
