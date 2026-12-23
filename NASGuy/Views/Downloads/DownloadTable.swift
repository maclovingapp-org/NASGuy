import SwiftUI

/// The downloads in a native table: columns sort, resize, reorder and hide.
struct DownloadTable: View {
    @Bindable var store: DownloadStore
    var onShowInFiles: (DownloadTask) -> Void
    @Environment(\.openWindow) private var openWindow
    @AppStorage("downloads.columns") private var columns = TableColumnCustomization<DownloadTask>()

    var body: some View {
        Table(store.visibleTasks, selection: $store.selection, sortOrder: $store.sortOrder, columnCustomization: $columns) {
            TableColumn("Name", value: \.sortTitle) { task in
                HStack(spacing: 6) {
                    LineIcon(task.status.symbol, size: 13).foregroundStyle(task.status.color).frame(width: 16)
                    Text(task.title).lineLimit(1).truncationMode(.middle)
                }
                .opacity(store.pendingIDs.contains(task.id) ? 0.5 : 1)
                .help(task.errorDescription ?? task.title)
            }
            .width(min: 140, ideal: 190)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)

            TableColumn("Progress", value: \.sortProgress) { task in
                ProgressCell(fraction: task.progress, tint: task.status.color)
            }
            .width(min: 90, ideal: 120)
            .customizationID("progress")

            TableColumn("Size", value: \.sortSize) { NumberCell(text: $0.size.map(Format.bytes)) }
                .width(min: 60, ideal: 74)
                .alignment(.trailing)
                .customizationID("size")

            TableColumn("Down", value: \.sortDownloadRate) { NumberCell(text: $0.status == .downloading ? Format.rate($0.downloadRate ?? 0) : nil) }
                .width(min: 66, ideal: 80)
                .alignment(.trailing)
                .customizationID("down")

            TableColumn("Up", value: \.sortUploadRate) { task in
                NumberCell(text: task.sourceType.isPeerToPeer && [.downloading, .seeding].contains(task.status) ? Format.rate(task.uploadRate ?? 0) : nil)
            }
            .width(min: 66, ideal: 80)
            .alignment(.trailing)
            .customizationID("up")

            TableColumn("Time Left", value: \.sortETA) { NumberCell(text: $0.eta.map(Format.duration)) }
                .width(min: 60, ideal: 76)
                .alignment(.trailing)
                .customizationID("eta")

            TableColumn("Status", value: \.sortStatus) { task in
                Text(task.status.title)
                    .foregroundStyle(task.status == .error ? AnyShapeStyle(Instrument.danger) : AnyShapeStyle(.secondary))
            }
            .width(min: 70, ideal: 92)
            .customizationID("status")

            TableColumn("Ratio", value: \.sortRatio) { task in
                NumberCell(text: task.sourceType.isPeerToPeer ? task.shareRatio?.formatted(.number.precision(.fractionLength(2))) : nil)
            }
            .width(min: 44, ideal: 52)
            .alignment(.trailing)
            .customizationID("ratio")

            TableColumn("Added", value: \.sortCreated) { Text(Format.shortDate($0.createdAt)).foregroundStyle(.secondary) }
                .width(min: 80, ideal: 120)
                .customizationID("added")

            TableColumn("Folder", value: \.sortDestination) { task in
                Text(task.destination ?? "--").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(task.destination ?? "")
            }
            .width(min: 80, ideal: 140)
            .customizationID("folder")
        }
        .alternatingRowBackgrounds()
        .scrollContentBackground(.hidden)
        .background(Instrument.card)
        .contextMenu(forSelectionType: DownloadTask.ID.self) { ids in
            DownloadContextMenu(store: store, ids: ids, onShowInFiles: onShowInFiles)
        } primaryAction: { ids in
            if let task = store.tasks.first(where: { ids.contains($0.id) }), task.sourceType == .bittorrent { openWindow(id: "torrent", value: task.id) }
        }
        .onDeleteCommand { store.requestDelete() }
        .onCopyCommand {
            store.linkedTasks.compactMap(\.uri).map { NSItemProvider(object: $0 as NSString) }
        }
        .accessibilityLabel("Downloads")
        .accessibilityIdentifier("download-table")
    }
}

/// A right-aligned number, or a dash when it doesn't apply.
private struct NumberCell: View {
    var text: String?

    var body: some View {
        Text(text ?? "--").monospacedDigit().foregroundStyle(text == nil ? .tertiary : .secondary).lineLimit(1)
    }
}

struct DownloadContextMenu: View {
    @Bindable var store: DownloadStore
    var ids: Set<DownloadTask.ID>
    var onShowInFiles: (DownloadTask) -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let tasks = store.tasks.filter { ids.contains($0.id) }
        if tasks.isEmpty {
            Button("Add Download…", systemImage: "plus") { store.isAddingDownload = true }.disabled(!store.canAdd)
            Divider()
            Button("Pause All", systemImage: "pause") { store.pauseAll() }.disabled(!store.canPauseAll)
            Button("Resume All", systemImage: "play") { store.resumeAll() }.disabled(!store.canResumeAll)
            Button("Remove Completed…", systemImage: "trash") { store.requestRemoveFinished() }.disabled(store.finishedTasks.isEmpty)
            Divider()
            Button("Refresh", systemImage: "arrow.clockwise") { store.refresh() }
        } else {
            if tasks.count == 1, let task = tasks.first {
                if task.sourceType == .bittorrent {
                    Button("Files, Trackers and Peers", systemImage: "list.bullet.rectangle") { openWindow(id: "torrent", value: task.id) }
                }
                if task.destination != nil {
                    Button("Show in Files", systemImage: "folder") { onShowInFiles(task) }
                }
                Divider()
            }
            Button("Pause", systemImage: "pause") { select { store.pauseSelected() } }
                .disabled(!tasks.contains { $0.status.isPausable })
            Button(tasks.allSatisfy { $0.status == .error } ? "Try Again" : "Resume", systemImage: "play") { select { store.resumeSelected() } }
                .disabled(!tasks.contains { $0.status.isResumable })
            Divider()
            Button(tasks.count == 1 ? "Copy Link" : "Copy Links", systemImage: "link") { select { store.copyLinks() } }
                .disabled(!tasks.contains { $0.uri?.contains(":") == true })
            Button("Change Folder…", systemImage: "folder.badge.gearshape") { select { store.isChoosingDestination = true } }
                .disabled(!tasks.contains { $0.status != .finished && $0.status != .seeding })
            Divider()
            Button("Remove…", systemImage: "trash", role: .destructive) { select { store.requestDelete() } }
        }
    }

    private func select(_ action: () -> Void) {
        store.selection = ids
        action()
    }
}
