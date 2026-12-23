import SwiftUI

/// Live CPU, memory, network and disk readings, each with its recent history.
struct PerformanceSection: View {
    var store: SystemMonitorStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: "Performance")
            if store.monitoringAvailable {
                let latest = store.latest
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Metrics.cardGap), count: 2), spacing: Metrics.cardGap) {
                    PerformanceTile(title: "CPU", value: percent(latest?.cpu), detail: store.snapshot?.cpuDescription,
                                    series: [.init(name: "CPU", values: store.samples.compactMap(\.cpu), color: Instrument.accent)], maximum: 100)
                    PerformanceTile(title: "Memory", value: percent(latest?.memory), detail: memoryDetail,
                                    series: [.init(name: "Memory", values: store.samples.compactMap(\.memory), color: Instrument.accent)], maximum: 100)
                    if let receive = latest?.networkReceive, let send = latest?.networkSend {
                        RateTile(title: "Network", first: ("Received", "arrow.down", receive, store.samples.compactMap(\.networkReceive)),
                                 second: ("Sent", "arrow.up", send, store.samples.compactMap(\.networkSend)))
                    }
                    if let read = latest?.diskRead, let write = latest?.diskWrite {
                        RateTile(title: "Disk Activity", first: ("Read", "arrow.down", read, store.samples.compactMap(\.diskRead)),
                                 second: ("Written", "arrow.up", write, store.samples.compactMap(\.diskWrite)))
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Performance. \(store.chartSummary)")
            } else {
                let needsAdmin = store.capabilities.systemMonitoring.summary == "Administrator permission required"
                    || store.capabilities.systemMonitoring == .limited("Basic information only")
                UnavailableNote(title: "Live performance isn’t available",
                                message: needsAdmin ? "CPU and memory usage need an administrator account. Files and Downloads keep working."
                                                    : "This NAS doesn’t offer CPU and memory usage to NAS Guy.")
            }
        }
    }

    private func percent(_ value: Double?) -> String { value.map { Format.percent($0 / 100) } ?? "--" }

    private var memoryDetail: String? {
        guard let latest = store.latest, let total = latest.memoryTotalBytes else { return nil }
        return latest.memoryUsedBytes.map { "\(Format.bytes($0)) of \(Format.bytes(total))" } ?? Format.bytes(total)
    }
}

private struct PerformanceTile: View {
    var title: String
    var value: String
    var detail: String?
    var series: [HistoryChart.Series]
    var maximum: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            }
            .frame(height: 20)
            HistoryChart(series: series, maximum: maximum, capacity: SystemMonitorStore.historyLimit) { Format.percent($0 / 100) }
            Text(detail ?? " ").font(.subheadline).foregroundStyle(.inkSecondary).lineLimit(1)
        }
        .padding(12)
        .frame(height: 158)
        .instrumentCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue([value, detail].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Two opposite data rates on one graph.
private struct RateTile: View {
    typealias Rate = (name: String, symbol: String, rate: Double, history: [Double])
    var title: String
    var first: Rate
    var second: Rate

    var body: some View {
        let scale = SpeedScale.fitting((first.history + second.history).max() ?? 0)
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).frame(height: 20)
            HistoryChart(series: [.init(name: first.name, values: first.history, color: Instrument.accent),
                                  .init(name: second.name, values: second.history, color: Instrument.second)],
                         maximum: scale.maximum, capacity: SystemMonitorStore.historyLimit) { value in
                value == 0 ? "0" : value == scale.maximum ? "\(scale.labels.last ?? "") \(scale.unit)" : ""
            }
            HStack(spacing: 16) {
                legend(first, color: Instrument.accent)
                legend(second, color: Instrument.second)
            }
        }
        .padding(12)
        .frame(height: 158)
        .instrumentCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(first.name) \(Format.rate(first.rate)), \(second.name) \(Format.rate(second.rate))")
    }

    private func legend(_ rate: Rate, color: Color) -> some View {
        HStack(spacing: 4) {
            LineIcon(rate.symbol, size: 10).foregroundStyle(color)
            Text("\(rate.name) \(Format.rate(rate.rate))").monospacedDigit().foregroundStyle(.inkSecondary)
        }
        .font(.subheadline)
        .lineLimit(1)
    }
}
