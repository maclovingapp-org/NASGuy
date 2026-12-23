import SwiftUI

/// Facts about the NAS itself.
struct DeviceSection: View {
    var store: SystemMonitorStore
    @State private var revealsSerial = false

    var body: some View {
        if let snapshot = store.snapshot {
            InstrumentSection("This NAS") {
                if let model = snapshot.model { row("Model", model) }
                if let version = snapshot.dsmVersion { row("DSM version", version) }
                if let cpu = snapshot.cpuDescription { row("Processor", cpu) }
                if let memory = snapshot.memoryBytes { row("Memory", Format.bytes(memory)) }
                if let temperature = snapshot.temperature {
                    InstrumentRow("Temperature") {
                        HStack(spacing: 8) {
                            Text(Format.temperature(temperature)).monospacedDigit()
                            if let health = snapshot.temperatureHealth { HealthLabel(state: health) }
                        }
                    }
                    Divider()
                }
                if let serial = snapshot.serial {
                    InstrumentRow("Serial number") {
                        HStack(spacing: 8) {
                            Text(revealsSerial ? serial : snapshot.maskedSerial ?? serial).monospacedDigit().textSelection(.enabled)
                            Button(revealsSerial ? "Hide" : "Show") { revealsSerial.toggle() }.buttonStyle(.link).foregroundStyle(Instrument.accent)
                        }
                    }
                    Divider()
                }
                InstrumentRow("Connection", value: store.route.title).help(store.route.explanation)
            }
        }
    }

    @ViewBuilder
    private func row(_ title: String, _ value: String) -> some View {
        InstrumentRow(title, value: value)
        Divider()
    }
}
