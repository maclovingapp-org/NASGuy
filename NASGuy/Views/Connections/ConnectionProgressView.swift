import SwiftUI

/// Progressive connection activity: a Mac-to-NAS link that fills as the work
/// completes, above every step and its state, so the user always knows what
/// NAS Guy is doing.
struct ConnectionProgressView: View {
    var flow: ConnectionFlow
    var onCancel: () -> Void

    private let steps = ConnectionStep.allCases

    var body: some View {
        VStack(spacing: 17) {
            VStack(spacing: 12) {
                ConnectionLinkGraphic(fraction: Double(flow.completedSteps.count) / Double(steps.count))
                VStack(spacing: 4) {
                    Text("Connecting to \(flow.draft.makeProfile(existing: flow.existingProfile).displayName)")
                        .font(.ui(.title3))
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text("This usually takes a few seconds.")
                        .foregroundStyle(.inkSecondary)
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.element) { index, step in
                    StepRow(step: step,
                            state: state(for: step),
                            railAbove: index == 0 ? nil : state(for: steps[index - 1]) == .done,
                            railBelow: index == steps.count - 1 ? nil : state(for: step) == .done)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .instrumentCard()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.large)
            }
        }
        .frame(maxWidth: 420)
        .padding(20)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("connection-progress")
    }

    private func state(for step: ConnectionStep) -> StepRow.State {
        if flow.completedSteps.contains(step) { return .done }
        if flow.currentStep == step { return .active }
        return .pending
    }
}

/// The Mac and the NAS joined by a line that fills with progress, with a soft
/// pulse travelling along the part still to come.
private struct ConnectionLinkGraphic: View {
    var fraction: Double
    @Environment(\.effectiveAccessibility) private var accessibility

    private let trackWidth: CGFloat = 132

    var body: some View {
        HStack(spacing: 12) {
            endpoint("laptopcomputer")
            track
            endpoint("server.rack")
        }
        .accessibilityElement()
        .accessibilityLabel("Connection progress")
        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }

    private func endpoint(_ symbol: String) -> some View {
        LineIcon(symbol)
            .iconSize(24)
            .foregroundStyle(.inkSecondary)
            .frame(width: 60, height: 60)
            .instrumentCard()
    }

    private var track: some View {
        let filled = max(4, trackWidth * fraction)
        return RoundedRectangle(cornerRadius: 2)
            .fill(Palette.track)
            .frame(width: trackWidth, height: 4)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Palette.accent)
                    .frame(width: filled, height: 4)
                    .motionAware(.smooth(duration: 0.35), value: fraction)
            }
            .overlay(alignment: .leading) {
                if !accessibility.reduceMotion && fraction < 1 {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        let phase = context.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 1.6) / 1.6
                        Circle()
                            .fill(Palette.accent)
                            .frame(width: 6, height: 6)
                            .opacity(sin(phase * .pi))
                            .offset(x: filled - 3 + (trackWidth - filled) * phase)
                    }
                }
            }
    }
}

/// One step on the progress rail. `railAbove` and `railBelow` say whether that
/// segment of the rail is complete; nil means the rail ends at this step.
struct StepRow: View {
    enum State { case pending, active, done }
    var step: ConnectionStep
    var state: State
    var railAbove: Bool?
    var railBelow: Bool?

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 2) {
                rail(railAbove)
                node.frame(width: 18, height: 18)
                rail(railBelow)
            }
            .frame(width: 18)
            Text(step.title)
                .foregroundStyle(state == .pending ? InkStyle.inkSecondary : InkStyle.ink)
                .fontWeight(state == .active ? .medium : .regular)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(step.title): \(state == .done ? "done" : state == .active ? "in progress" : "waiting")")
    }

    @ViewBuilder
    private var node: some View {
        switch state {
        case .done:
            LineIcon("checkmark.circle.fill")
                .iconSize(16)
                .foregroundStyle(Palette.accent)
        case .active:
            ProgressView().controlSize(.small)
        case .pending:
            Circle()
                .strokeBorder(InkStyle.inkTertiary, lineWidth: 1.5)
                .frame(width: 10, height: 10)
        }
    }

    /// A rail segment; stays in the layout when absent so nodes keep their spacing.
    private func rail(_ complete: Bool?) -> some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(complete == true ? Palette.accent.opacity(0.55) : Palette.track)
            .frame(width: 2)
            .frame(maxHeight: .infinity)
            .opacity(complete == nil ? 0 : 1)
    }
}

/// What this account can use on this NAS. Missing packages and permissions
/// are stated plainly; they never fail the whole connection.
struct CapabilitySummaryView: View {
    var flow: ConnectionFlow
    var report: CapabilityReport
    var finishTitle: String
    var onFinish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                LineIcon("checkmark.seal.fill")
                    .iconSize(22)
                    .foregroundStyle(Palette.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connected to \(flow.draft.makeProfile(existing: flow.existingProfile).displayName)")
                        .font(.ui(.title3))
                    Text(allAvailable ? "Everything’s ready." : "Some features aren’t available for this account.")
                        .foregroundStyle(.inkSecondary)
                }
                Spacer()
                if let route = flow.route { RouteBadge(route: route) }
            }

            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                ForEach(report.rows, id: \.title) { row in
                    GridRow {
                        Text(row.title)
                            .gridColumnAlignment(.leading)
                        HStack(spacing: 6) {
                            LineIcon(row.availability.isAvailable ? "checkmark.circle.fill" : "minus.circle")
                                .foregroundStyle(row.availability.isAvailable ? Palette.accent : Palette.inkSecondary)
                            Text(row.availability.summary)
                                .foregroundStyle(row.availability.isAvailable ? InkStyle.ink : InkStyle.inkSecondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.fill, in: RoundedRectangle(cornerRadius: 7))
            .accessibilityIdentifier("capability-summary")

            if flow.route == .relay {
                Label(ConnectionRoute.relay.explanation, icon: "info.circle")
                    .font(.ui(.body))
                    .foregroundStyle(.inkSecondary)
            }
            if let version = report.dsmVersion {
                Text(version)
                    .font(.ui(.subheadline))
                    .foregroundStyle(.inkSecondary)
            }

            HStack {
                Spacer()
                Button {
                    onFinish()
                } label: {
                    Text(finishTitle).frame(minWidth: 100)
                }
                .buttonStyle(PillButtonStyle(kind: .primary, height: 28))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("finish-connection")
            }
        }
        .padding(20)
    }

    private var allAvailable: Bool {
        report.rows.allSatisfy { $0.availability == .available }
    }
}
