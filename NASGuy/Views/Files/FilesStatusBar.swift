import SwiftUI

extension FileBrowserStore {
    /// "8 items", or "500 of 1,200 items" while more are still to load.
    var itemCountText: String {
        guard hasLoadedOnce, loadError == nil || !items.isEmpty else { return "" }
        let loaded = items.count
        if let all = paging.total, case let total = all - leavingCount, total > loaded {
            return "\(loaded.formatted()) of \(total.formatted()) items"
        }
        return loaded == 1 ? "1 item" : "\(loaded.formatted()) items"
    }

    /// The status line: "3 of 8 selected, 12 MB, 2.1 TB available".
    var statusText: String {
        var parts: [String] = []
        let count = isSearchActive ? "\(searchTotal.formatted()) result\(searchTotal == 1 ? "" : "s")" : itemCountText
        if selection.isEmpty {
            parts.append(count)
        } else {
            let selected = selectedItems
            parts.append("\(selected.count.formatted()) of \(listedItems.count.formatted()) selected")
            let sizes = selected.filter { !$0.isDirectory }.compactMap(\.size)
            if !sizes.isEmpty { parts.append(Format.bytes(sizes.reduce(0, +))) }
        }
        if let freeBytes { parts.append("\(Format.bytes(freeBytes)) available") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Below the files: running operations, then the item count with the icon-size
/// slider.
struct FilesStatusBar: View {
    @Bindable var store: FileBrowserStore
    var viewMode: FilesViewMode
    @AppStorage("files.iconSize") private var iconSize = 64.0

    var body: some View {
        let showsPaging = store.paging.hasMore && !store.isSearchActive
        let showsSearchMore = store.isSearchActive && store.searchHasMore && !store.isSearching
        VStack(spacing: 0) {
            // Quick work just happens; only what takes a while, or fails, gets a row.
            ForEach(store.operations.filter { $0.state != .finished }) { operation in
                SlowOperationRow(operation: operation) { store.stopOperation(operation.id) }
            }
            Divider()
            ZStack {
                Text(store.statusText)
                    .monospacedDigit()
                    .foregroundStyle(.inkSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 120)
                HStack(spacing: 8) {
                    if store.isLoading && store.hasLoadedOnce { DelayedSpinner(label: "Refreshing").controlSize(.mini) }
                    Spacer()
                    if showsPaging || showsSearchMore {
                        if store.isLoadingMore { ProgressView().controlSize(.mini) }
                        Button("Load More") {
                            if showsPaging { store.loadMore() } else { store.loadMoreSearchResults() }
                        }
                        .controlSize(.mini)
                        .disabled(store.isLoadingMore)
                        .accessibilityIdentifier("load-more")
                    }
                    if viewMode == .grid {
                        Slider(value: $iconSize, in: FileIconController.iconSizes)
                            .controlSize(.mini)
                            .frame(width: 90)
                            .help("Icon size")
                            .accessibilityLabel("Icon size")
                    }
                }
            }
            .font(.subheadline)
            .padding(.horizontal, Metrics.contentInset)
            .frame(height: 26)
        }
    }
}

private struct SlowOperationRow: View {
    var operation: FileOperation
    var onStop: () -> Void
    @State private var isSlow = false

    var body: some View {
        VStack(spacing: 0) {
            if isSlow || operation.state != .running {
                Divider()
                OperationRow(operation: operation, onStop: onStop)
            }
        }
        .task {
            let shown = Date.now.timeIntervalSince(operation.startedAt)
            try? await Task.sleep(for: .seconds(max(0, 0.8 - shown)))
            if !Task.isCancelled { isSlow = true }
        }
    }
}

/// One running operation on the NAS, with progress and Stop.
struct OperationRow: View {
    var operation: FileOperation
    var onStop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            LineIcon(symbol).foregroundStyle(tint).frame(width: 16)
            Text(operation.summary).lineLimit(1)
            if operation.state == .running {
                ProgressCell(fraction: operation.progress, tint: Palette.accent).frame(maxWidth: 220)
                Spacer()
                Button("Stop", action: onStop)
                    .controlSize(.small)
                    .help("Ask the NAS to stop. Items already processed stay changed.")
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, Metrics.contentInset)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch operation.state {
        case .running:
            switch operation.kind {
            case .delete: "trash"
            case .compress, .extract: "archivebox"
            default: "doc.on.doc"
            }
        case .finished: "checkmark.circle.fill"
        case .cancelled: "stop.circle"
        case .failed, .partial: "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch operation.state {
        case .running, .cancelled: Palette.inkSecondary
        case .finished: Palette.success
        case .failed: Palette.critical
        case .partial: Palette.warning
        }
    }
}
