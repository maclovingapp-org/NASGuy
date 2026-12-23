import SwiftUI

/// The station's download and upload speed, always on screen: the number, how
/// many tasks are moving data, and the last few minutes as a graph.
struct SpeedStrip: View {
    var store: DownloadStore

    var body: some View {
        HStack(spacing: Metrics.cardGap) {
            SpeedCard(title: "Download", symbol: "arrow.down", rate: store.aggregateDownloadRate, history: store.rateHistory,
                      color: Instrument.accent, tasks: store.downloadingNowCount, limit: store.serverSettings?.torrentDownloadLimit)
            SpeedCard(title: "Upload", symbol: "arrow.up", rate: store.aggregateUploadRate, history: store.uploadRateHistory,
                      color: Instrument.second, tasks: store.uploadingNowCount, limit: store.serverSettings?.torrentUploadLimit)
        }
        .frame(height: 84)
    }
}

private struct SpeedCard: View {
    var title: String
    var symbol: String
    var rate: Double
    var history: [Double]
    var color: Color
    var tasks: Int
    /// The BitTorrent limit in KB/s, 0 for none.
    var limit: Int?

    var body: some View {
        let scale = SpeedScale.fitting(max(history.max() ?? 0, rate))
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    LineIcon(symbol, size: 11).foregroundStyle(color)
                    Text(title).foregroundStyle(.inkSecondary)
                }
                Text(Format.rate(rate))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                Text(detail).font(.subheadline).foregroundStyle(.inkSecondary)
            }
            .lineLimit(1)
            .frame(width: 116, alignment: .leading)
            HistoryChart(series: [.init(name: title, values: history, color: color)], maximum: scale.maximum, capacity: 180)
                .overlay(alignment: .topTrailing) {
                    Text("\(scale.labels.last ?? "") \(scale.unit)").font(.subheadline).foregroundStyle(.inkTertiary).fixedSize()
                }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .instrumentCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) speed")
        .accessibilityValue("\(Format.rate(rate)), \(detail)")
    }

    private var detail: String {
        if let limit, limit > 0 { return "Limit \(Format.rate(Double(limit) * 1000))" }
        return tasks == 1 ? "1 active task" : "\(tasks.formatted()) active tasks"
    }
}
