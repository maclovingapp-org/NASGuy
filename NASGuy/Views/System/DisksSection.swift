import SwiftUI

/// Individual disks: name, model, size, temperature, health.
struct DisksSection: View {
    var store: SystemMonitorStore

    var body: some View {
        if let disks = store.storage?.disks, !disks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeading(title: "Disks", trailing: summary(disks))
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 0) {
                    GridRow {
                        Text("Disk")
                        Text("Model")
                        Text("Size").gridColumnAlignment(.trailing)
                        Text("Temperature").gridColumnAlignment(.trailing)
                        Text("Health")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.inkSecondary)
                    .frame(height: 30)
                    .accessibilityHidden(true)
                    ForEach(disks) { disk in
                        Divider()
                        GridRow {
                            Label(disk.name, icon: disk.isSSD == true ? "memorychip" : "internaldrive").fixedSize()
                            Text(disk.displayModel ?? "--")
                                .foregroundStyle(.inkSecondary)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(Format.bytes(disk.sizeBytes)).monospacedDigit().foregroundStyle(.inkSecondary).fixedSize()
                            Text(disk.temperature.map(Format.temperature) ?? "--").monospacedDigit().foregroundStyle(.inkSecondary).fixedSize()
                            HealthLabel(state: disk.health).fixedSize()
                        }
                        .lineLimit(1)
                        .frame(height: 36)
                    }
                }
                .padding(.horizontal, 14)
                .instrumentCard()
            }
        }
    }

    private func summary(_ disks: [Disk]) -> String {
        let healthy = disks.count { $0.health == .healthy }
        return healthy == disks.count ? "All \(disks.count) healthy" : "\(healthy) of \(disks.count) healthy"
    }
}
