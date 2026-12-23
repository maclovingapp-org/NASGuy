import AppKit
import SwiftUI

// MARK: - Colors
//
// The roles views use, each one a system color, so light, dark and
// high-contrast modes follow the system.

enum Palette {
    static let canvas = Instrument.ground
    static let surface = Instrument.card
    static let hairline = Color(nsColor: .separatorColor)

    static let ink = Instrument.ink
    static let inkSecondary = Instrument.ink2
    static let inkTertiary = Instrument.ink3

    static let fill = Instrument.well
    static let track = Instrument.pressed

    static let accent = Instrument.accent

    static let success = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)
    static let critical = Color(nsColor: .systemRed)

    /// The soft background for a status color.
    static func wash(_ color: Color) -> Color { color.opacity(0.12) }

    static let shadow = Color.black.opacity(0.16)
}

/// Text and icon color that behaves like the system's label colors. It follows
/// the appearance of the view it's in and turns white on a selected table row.
/// Use `.ink`, `.inkSecondary`, `.inkTertiary` with `foregroundStyle`.
struct InkStyle: ShapeStyle {
    enum Level { case primary, secondary, tertiary }
    var level: Level

    func resolve(in environment: EnvironmentValues) -> some ShapeStyle {
        switch level {
        case .primary: AnyShapeStyle(HierarchicalShapeStyle.primary)
        // Stronger than the system's secondary and tertiary, still following
        // the surface (white on a selected row).
        case .secondary: AnyShapeStyle(HierarchicalShapeStyle.primary.opacity(0.78))
        case .tertiary: AnyShapeStyle(HierarchicalShapeStyle.primary.opacity(0.64))
        }
    }
}

extension ShapeStyle where Self == InkStyle {
    static var ink: InkStyle { InkStyle(level: .primary) }
    static var inkSecondary: InkStyle { InkStyle(level: .secondary) }
    static var inkTertiary: InkStyle { InkStyle(level: .tertiary) }
}

extension View {
    /// The default text color for a window or sheet.
    func nasGuyColors() -> some View {
        foregroundStyle(.ink)
    }

    /// A sheet's text. Sheets keep the system's own background.
    func nasGuySheet() -> some View {
        nasGuyColors()
    }
}

extension HealthState {
    var color: Color {
        switch self {
        case .healthy: Palette.success
        case .attention: Palette.warning
        case .critical: Palette.critical
        case .unknown: Palette.inkSecondary
        }
    }
}

extension DownloadTaskStatus {
    var color: Color {
        switch self {
        case .downloading, .finishing, .extracting, .hashChecking: Palette.accent
        case .finished, .seeding: Palette.success
        case .paused, .waiting, .fileHostingWaiting: Palette.inkSecondary
        case .error: Palette.critical
        case .unknown: Palette.warning
        }
    }
}

extension LinkState {
    /// Link state in the sidebar, the only place it's shown as a color.
    var sidebarColor: Color {
        switch self {
        case .connected: Palette.success
        case .reconnecting, .restarting, .shuttingDown: Palette.warning
        case .offline: Palette.critical
        case .poweredOff, .signedOut: Palette.inkSecondary
        }
    }
}
