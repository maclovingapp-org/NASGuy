import Foundation
import os

/// Byte unit preference from Settings. Decimal matches Finder; binary matches
/// what DSM shows in some storage views.
enum ByteUnitStyle: String, CaseIterable, Identifiable, Sendable, Codable {
    case decimal
    case binary

    var id: String { rawValue }
    var title: String {
        switch self {
        case .decimal: "Decimal (1 KB = 1,000 bytes)"
        case .binary: "Binary (1 KiB = 1,024 bytes)"
        }
    }
}

/// Locale-aware formatting used everywhere so bytes, rates, and times are
/// consistent between Files, Downloads, System, and transfers.
enum Format {
    private static let styleLock = OSAllocatedUnfairLock(initialState: ByteUnitStyle.decimal)

    /// Set from Settings on the main actor; read from any formatting context.
    static var byteStyle: ByteUnitStyle {
        get { styleLock.withLock { $0 } }
        set { styleLock.withLock { $0 = newValue } }
    }

    static func bytes(_ value: Int64?) -> String {
        guard let value, value >= 0 else { return "—" }
        let style = byteStyle
        // The system formatter says "Zero kB"; keep it a number like every other size.
        if value == 0 { return style == .binary ? "0 KiB" : "0 KB" }
        let key = ByteKey(value: value, binary: style == .binary)
        if let cached = byteCache.withLock({ $0[key] }) { return cached }
        // The system writes "kB" beside "MB" and "GB"; the app says KB everywhere.
        let text = value.formatted(.byteCount(style: style == .binary ? .memory : .file)).replacing("kB", with: "KB")
        byteCache.withLock { cache in
            // Bounded: lists show a few thousand distinct sizes at most.
            if cache.count >= 4_096 { cache.removeAll(keepingCapacity: true) }
            cache[key] = text
        }
        return text
    }

    /// Formatted byte counts, keyed by value and unit style. Byte-count
    /// formatting is costly and rows redraw it on every scroll and selection.
    private struct ByteKey: Hashable { var value: Int64; var binary: Bool }
    private static let byteCache = OSAllocatedUnfairLock(initialState: [ByteKey: String]())

    static func bytes(_ value: Int64) -> String {
        bytes(Optional(value))
    }

    static func rate(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond, bytesPerSecond.isFinite, bytesPerSecond >= 0 else { return "—" }
        if bytesPerSecond < 1 { return "0 KB/s".replacingOccurrences(of: "KB", with: byteStyle == .binary ? "KiB" : "KB") }
        return bytes(Int64(bytesPerSecond)) + "/s"
    }

    static func percent(_ fraction: Double?) -> String {
        guard let fraction, fraction.isFinite else { return "—" }
        return min(max(fraction, 0), 1).formatted(.percent.precision(.fractionLength(0)))
    }

    static func percentValue(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return (value / 100).formatted(.percent.precision(.fractionLength(0)))
    }

    /// "3 min", "1 hr, 5 min", "2 days, 4 hr" style durations.
    static func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
        if seconds < 60 { return seconds < 1 ? "Less than a second" : "\(Int(seconds)) sec" }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = seconds >= 86_400 ? [.day, .hour] : [.hour, .minute]
        return formatter.string(from: seconds) ?? "—"
    }

    static func date(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// "Aug 29, 4:10 PM", with the year only when it isn't this one. For narrow columns.
    static func shortDate(_ date: Date?, now: Date = .now, calendar: Calendar = .current) -> String {
        guard let date else { return "—" }
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return date.formatted(style.hour().minute()) }
        return date.formatted(style.year())
    }

    static func relative(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(.relative(presentation: .named))
    }

    static func temperature(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return "—" }
        return Measurement(value: celsius, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
    }
}
