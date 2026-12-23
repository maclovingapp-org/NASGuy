import Charts
import SwiftUI

/// Recent readings as a line over a flat fill, newest at the right. The line
/// starts at the right and fills the width as readings come in.
struct HistoryChart: View {
    struct Series: Identifiable {
        var name: String
        var values: [Double]
        var color: Color
        var id: String { name }
    }

    var series: [Series]
    var maximum: Double
    /// How many readings the full width holds.
    var capacity: Int
    /// Labels for the grid lines, or nil for a bare chart.
    var gridLabel: ((Double) -> String)?

    var body: some View {
        Chart {
            ForEach(series) { line in
                let shown = line.values.suffix(capacity)
                ForEach(Array(shown.enumerated()), id: \.offset) { index, value in
                    let x = capacity - shown.count + index
                    AreaMark(x: .value("Reading", x), yStart: .value("Zero", 0), yEnd: .value(line.name, min(value, maximum)),
                             series: .value("Series", line.name))
                        .foregroundStyle(line.color.opacity(0.12))
                    LineMark(x: .value("Reading", x), y: .value(line.name, min(value, maximum)), series: .value("Series", line.name))
                        .foregroundStyle(line.color)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                }
            }
        }
        .chartXScale(domain: 0...max(capacity - 1, 1))
        .chartYScale(domain: 0...max(maximum, 1))
        .chartXAxis(.hidden)
        .chartLegend(.hidden)
        .chartYAxis {
            if let gridLabel {
                AxisMarks(position: .trailing, values: [0, maximum / 2, maximum]) { mark in
                    AxisGridLine().foregroundStyle(Palette.hairline)
                    AxisValueLabel {
                        if let value = mark.as(Double.self) { Text(gridLabel(value)).font(.subheadline).foregroundStyle(.inkSecondary) }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}
