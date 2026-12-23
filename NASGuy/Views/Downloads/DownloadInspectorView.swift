import SwiftUI

/// Details of the selected download, or a summary of several or of the station.
/// Missing values are left out, never shown as invented zeros.
struct DownloadInspectorView: View {
    @Bindable var store: DownloadStore

    var body: some View {
        let selected = store.selectedTasks
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if selected.count == 1, let task = selected.first {
                        TaskDetails(task: task)
                    } else if selected.count > 1 {
                        SelectionSummary(tasks: selected)
                    } else {
                        StationSummary(store: store)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            if !selected.isEmpty {
                Divider().padding(.horizontal, 16)
                TaskActions(store: store, tasks: selected).padding(16)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("download-inspector")
    }
}

private struct TaskDetails: View {
    var task: DownloadTask
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(task.title)
                .font(.headline)
                .lineLimit(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Label {
                Text(task.status.title)
            } icon: {
                LineIcon(task.status.symbol).foregroundStyle(task.status.color)
            }
            .foregroundStyle(.inkSecondary)
        }
        if let error = task.errorDescription {
            Text(error).foregroundStyle(Palette.critical).fixedSize(horizontal: false, vertical: true)
        }
        if task.status == .unknown {
            Text("Download Station reported a status NAS Guy doesn’t recognize.").foregroundStyle(.inkSecondary)
        }
        ProgressCell(fraction: task.progress, tint: task.status.color)

        InspectorSection(title: "Transfer") {
            InspectorFact("Download", Format.rate(task.downloadRate ?? 0))
            InspectorFact("Upload", task.sourceType.isPeerToPeer ? Format.rate(task.uploadRate ?? 0) : nil)
            InspectorFact("Time left", task.eta.map(Format.duration))
            InspectorFact("Downloaded", task.downloaded.map { done in
                task.size.map { "\(Format.bytes(done)) of \(Format.bytes($0))" } ?? Format.bytes(done)
            })
            if task.sourceType.isPeerToPeer {
                InspectorFact("Uploaded", task.uploaded.map(Format.bytes))
                InspectorFact("Share ratio", task.shareRatio?.formatted(.number.precision(.fractionLength(2))))
                InspectorFact("Peers", task.connectedPeers.map { peers in task.totalPeers.map { "\(peers) of \($0)" } ?? "\(peers)" })
                InspectorFact("Seeds", task.connectedSeeders.map(String.init))
            }
        }
        InspectorSection(title: "Information") {
            InspectorFact("Source", task.sourceType.title)
            InspectorFact("Added", task.createdAt.map { Format.shortDate($0) })
            InspectorFact("Completed", task.completedAt.map { Format.shortDate($0) })
            InspectorFact("Folder", task.destination)
        }
        if task.sourceType == .bittorrent {
            InspectorSection(title: "Files") {
                ForEach(task.files.prefix(6)) { file in
                    HStack {
                        Text(file.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(Format.bytes(file.size)).monospacedDigit().foregroundStyle(.inkSecondary)
                    }
                    .font(.subheadline)
                }
                Button(task.files.count > 6 ? "Show All \(task.files.count.formatted()) Files, Trackers and Peers" : "Files, Trackers and Peers") {
                    openWindow(id: "torrent", value: task.id)
                }
                .buttonStyle(.link)
                .foregroundStyle(Instrument.accent)
                .font(.subheadline)
            }
        }
    }
}

private struct SelectionSummary: View {
    var tasks: [DownloadTask]

    var body: some View {
        Text("\(tasks.count) downloads").font(.headline)
        InspectorSection(title: "Information") {
            InspectorFact("Total size", Format.bytes(tasks.compactMap(\.size).reduce(0, +)))
            InspectorFact("Download", Format.rate(tasks.compactMap(\.downloadRate).reduce(0, +)))
            InspectorFact("Upload", Format.rate(tasks.compactMap(\.uploadRate).reduce(0, +)))
        }
    }
}

private struct StationSummary: View {
    var store: DownloadStore

    var body: some View {
        let counts = store.statusCounts
        VStack(alignment: .leading, spacing: 2) {
            Text("Download Station").font(.headline)
            Text("On \(store.connection.profile.displayName)").font(.subheadline).foregroundStyle(.inkSecondary)
        }
        InspectorSection(title: "Tasks") {
            InspectorFact("Downloading", counts.downloading.formatted())
            InspectorFact("Waiting", counts.waiting.formatted())
            InspectorFact("Seeding", counts.seeding.formatted())
            InspectorFact("Paused", counts.paused.formatted())
            InspectorFact("Failed", counts.failed.formatted())
            InspectorFact("Share ratio", store.shareRatio?.formatted(.number.precision(.fractionLength(2))))
        }
        InspectorSection(title: "Settings") {
            if let settings = store.serverSettings {
                InspectorFact("Download limit", limit(settings.torrentDownloadLimit))
                InspectorFact("Upload limit", limit(settings.torrentUploadLimit))
                InspectorFact("Schedule", settings.usesSchedule.map { $0 ? "On" : "Off" })
            }
            InspectorFact("Default folder", store.defaultDestination)
            if store.canChangeSettings {
                Button("Change…") { store.isEditingSettings = true }.buttonStyle(.link).foregroundStyle(Instrument.accent).font(.subheadline)
            }
        }
    }

    private func limit(_ value: Int) -> String { value > 0 ? Format.rate(Double(value) * 1000) : "None" }
}

/// The selection's actions, pinned under the details.
private struct TaskActions: View {
    var store: DownloadStore
    var tasks: [DownloadTask]

    var body: some View {
        HStack(spacing: 8) {
            if tasks.contains(where: \.status.isPausable) {
                Button { store.pauseSelected() } label: { Text("Pause").frame(maxWidth: .infinity) }.disabled(!store.canPause)
            } else if tasks.contains(where: \.status.isResumable) {
                Button { store.resumeSelected() } label: {
                    Text(tasks.allSatisfy { $0.status == .error } ? "Try Again" : "Resume").frame(maxWidth: .infinity)
                }
                .disabled(!store.canResume)
            }
            Button(role: .destructive) { store.requestDelete() } label: { Text("Remove…").frame(maxWidth: .infinity) }.disabled(!store.canDelete)
        }
        .controlSize(.large)
    }
}
