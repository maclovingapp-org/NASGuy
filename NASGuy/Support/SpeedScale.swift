import Foundation

/// The range a speed graph shows: a round top value (500 KB/s, then 1, 2 or 5
/// times a power of ten in MB/s and GB/s) that fits the recent peak, so the
/// graph only rescales when the speed outgrows it or stays well under it.
struct SpeedScale: Equatable {
    /// The top of the scale, in bytes per second.
    var maximum: Double
    /// The unit the labels are in ("KB/s", "MB/s").
    var unit: String
    /// The six labels from 0 to the top, in `unit`.
    var labels: [String]

    static func fitting(_ peak: Double, binary: Bool = Format.byteStyle == .binary) -> SpeedScale {
        let base: Double = binary ? 1024 : 1000
        let units = binary ? ["KiB/s", "MiB/s", "GiB/s"] : ["KB/s", "MB/s", "GB/s"]
        // (top in its unit, unit index), smallest first.
        let candidates: [(Double, Int)] = [(500, 0)]
            + [1, 2, 5, 10, 20, 50, 100, 200, 500].map { ($0, 1) }
            + [1, 2, 5, 10].map { ($0, 2) }
        let reading = peak.isFinite ? max(peak, 0) : 0
        let (top, unitIndex) = candidates.first { $0.0 * pow(base, Double($0.1 + 1)) >= reading } ?? candidates[candidates.count - 1]
        let labels = (0...5).map { (top * Double($0) / 5).formatted(.number.precision(.fractionLength(0...1))) }
        return SpeedScale(maximum: top * pow(base, Double(unitIndex + 1)), unit: units[unitIndex], labels: labels)
    }
}
