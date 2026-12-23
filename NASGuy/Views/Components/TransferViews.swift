import SwiftUI

/// Compact sidebar row summarizing transfers; opens the transfer list.
struct TransferSidebarRow: View {
    @Environment(AppStore.self) private var store
    @State private var showing = false

    var body: some View {
        @Bindable var store = store
        Button {
            showing.toggle()
        } label: {
            HStack(spacing: 8) {
                TransferGauge(fraction: store.transfers.overallFraction, active: store.transfers.hasActivity,
                              failed: store.transfers.failedCount > 0 && !store.transfers.hasActivity)
                Text(store.transfers.hasActivity ? "Transfers" : "Transfers finished")
                    .lineLimit(1)
                Spacer(minLength: 4)
                if store.transfers.hasActivity {
                    Text(Format.percent(store.transfers.overallFraction))
                        .font(.ui(.subheadline))
                        .monospacedDigit()
                        .foregroundStyle(.inkSecondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .instrumentHelp(store.transfers.summary)
        .accessibilityLabel("Transfers: \(store.transfers.summary)")
        .accessibilityValue(store.transfers.overallFraction.map { Format.percent($0) } ?? "")
        .accessibilityIdentifier("sidebar-transfers")
        .popover(isPresented: $showing, arrowEdge: .trailing) {
            TransferListView().nasGuyColors()
        }
        .onChange(of: store.showTransfersRequested) { _, requested in
            if requested { showing = true; store.showTransfersRequested = false }
        }
        // A request made before this row appeared (a banner, a launch hook).
        .onAppear {
            if store.showTransfersRequested { showing = true; store.showTransfersRequested = false }
        }
    }
}

/// Small circular progress indicator for transfer activity.
struct TransferGauge: View {
    var fraction: Double?
    var active: Bool
    var failed: Bool

    var body: some View {
        ZStack {
            Circle().stroke(Palette.track, lineWidth: 2.5)
            if failed {
                LineIcon("exclamationmark")
                    .iconSize(8)
                    .foregroundStyle(Palette.warning)
            } else if let fraction, active {
                Circle()
                    .trim(from: 0, to: min(max(fraction, 0.02), 1))
                    .stroke(Palette.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else if active {
                ProgressView().controlSize(.mini)
            } else {
                LineIcon("checkmark")
                    .iconSize(7)
                    .foregroundStyle(Palette.success)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// Transfer list with progress, speed, cancellation, and retry.
struct TransferListView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Transfers").font(.headline)
                Spacer()
                if store.transfers.hasActivity {
                    Text(Format.rate(store.transfers.aggregateSpeed))
                        .font(.ui(.body))
                        .monospacedDigit()
                        .foregroundStyle(.inkSecondary)
                }
            }
            .padding([.horizontal, .top], 12)
            .padding(.bottom, 8)
            InstrumentRowDivider()
            if store.transfers.visible.isEmpty {
                InstrumentEmptyState("No transfers", systemImage: "arrow.up.arrow.down",
                                       description: Text("Uploads and downloads you start appear here."))
                    .frame(height: 180)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.transfers.visible.reversed()) { record in
                            TransferRow(record: record)
                            InstrumentRowDivider().padding(.leading, 40)
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
            InstrumentRowDivider()
            HStack {
                Text("\(store.transfers.history.count) in history")
                    .font(.ui(.subheadline))
                    .foregroundStyle(.inkSecondary)
                Spacer()
                if store.transfers.hasActivity {
                    Button("Cancel All") { store.transfers.cancelAll() }
                        .controlSize(.small)
                }
                Button("Clear Finished") { store.transfers.clearFinished() }
                    .controlSize(.small)
                    .disabled(store.transfers.visible.allSatisfy(\.state.isActive))
            }
            .padding(10)
        }
        .frame(width: 420)
    }
}

struct TransferRow: View {
    @Environment(AppStore.self) private var store
    var record: TransferRecord

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            LineIcon(record.direction == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                .iconSize(15)
                .foregroundStyle(iconColor)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(record.filename)
                    .font(.ui(.body))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if record.state == .running || record.state == .queued {
                    ProgressCell(fraction: record.state == .queued ? 0 : record.fraction, showsPercent: false)
                }
                Text(detail)
                    .font(.ui(.subheadline))
                    .monospacedDigit()
                    .foregroundStyle(record.state == .failed ? AnyShapeStyle(Palette.critical) : AnyShapeStyle(.inkSecondary))
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            switch record.state {
            case .queued, .running:
                Button {
                    store.transfers.cancel(record.id)
                } label: {
                    LineIcon("xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.inkSecondary)
                .instrumentHelp("Cancel")
                .accessibilityLabel("Cancel \(record.filename)")
            case .failed, .cancelled:
                if record.state == .cancelled || record.isRecoverable {
                    Button {
                        store.transfers.retry(record.id)
                    } label: {
                        LineIcon("arrow.clockwise.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.inkSecondary)
                    .instrumentHelp("Try Again")
                    .accessibilityLabel("Try \(record.filename) again")
                }
            case .completed:
                LineIcon("checkmark.circle.fill")
                    .foregroundStyle(Palette.success)
                    .accessibilityLabel("Done")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private var iconColor: Color {
        switch record.state {
        case .failed: Palette.critical
        case .completed: Palette.success
        case .cancelled: Palette.inkSecondary
        default: Palette.accent
        }
    }

    private var detail: String {
        switch record.state {
        case .queued:
            return "Waiting · \(Format.bytes(record.totalBytes))"
        case .running:
            var parts = ["\(Format.bytes(record.completedBytes)) of \(Format.bytes(record.totalBytes))"]
            if let speed = record.bytesPerSecond { parts.append(Format.rate(speed)) }
            if let remaining = record.remainingTime { parts.append("\(Format.duration(remaining)) left") }
            return parts.joined(separator: " · ")
        case .completed:
            return "\(Format.bytes(record.totalBytes ?? record.completedBytes)) · \(record.direction == .upload ? "Uploaded to" : "Saved to") \(record.destination)"
        case .failed:
            return [record.failureTitle, record.failureMessage].compactMap { $0 }.joined(separator: ": ")
        case .cancelled:
            return "Cancelled"
        }
    }
}

extension String {
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}
