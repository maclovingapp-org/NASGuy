import SwiftUI

/// Overall health in one line, then what needs attention. Partial information
/// is labeled as such rather than presented as healthy.
struct HealthHeader: View {
    var store: SystemMonitorStore

    var body: some View {
        let overall = store.overall
        HStack(alignment: .top, spacing: 12) {
            LineIcon(overall.state.symbol, size: 26)
                .foregroundStyle(overall.isInference ? Instrument.ink2 : overall.state.color)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(overall.headline)
                    .font(.title3.weight(.semibold))
                    .accessibilityIdentifier("health-headline")
                if !facts.isEmpty { Text(facts).foregroundStyle(.inkSecondary) }
                ForEach(overall.details, id: \.self) { detail in
                    Text(detail).foregroundStyle(overall.isInference ? Instrument.ink2 : overall.state.color)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .instrumentCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Overall health: \(overall.state.title). \(overall.headline)")
    }

    private var facts: String {
        let dsm = store.snapshot?.dsmVersion.map { $0.hasPrefix("DSM") ? $0 : "DSM \($0)" }
        return [store.snapshot?.model, dsm, store.snapshot?.uptime.map { "up \(Format.duration($0))" }].compactMap { $0 }.joined(separator: ", ")
    }
}
