import SwiftUI

/// Get Info, as in Finder's preview column: a preview, the name, and the facts
/// about the selected item, several items, or the current folder.
struct FileInspectorView: View {
    @Bindable var store: FileBrowserStore

    var body: some View {
        let selected = store.selectedItems
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if selected.count == 1, let item = selected.first {
                    SingleFileInspector(store: store, item: item)
                } else if selected.count > 1 {
                    MultipleSelectionInspector(items: selected)
                } else {
                    FolderSummary(store: store)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !selected.isEmpty {
                InspectorActions(store: store, items: selected).padding(16)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("file-inspector")
    }
}

private struct InspectorActions: View {
    var store: FileBrowserStore
    var items: [RemoteFile]

    var body: some View {
        HStack(spacing: 8) {
            if let item = items.first, items.count == 1 {
                Button { if item.isDirectory { store.open(item) } else { store.preview(item) } } label: { Text(item.isDirectory ? "Open" : "Quick Look").frame(maxWidth: .infinity) }
            }
            Button { store.downloadSelection() } label: { Text("Download…").frame(maxWidth: .infinity) }
                .disabled(!store.canDownload)
        }
        .controlSize(.large)
    }
}

/// A name over a quieter second line.
private struct InspectorTitle: View {
    var title: String
    var subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline).textSelection(.enabled).lineLimit(4)
            Text(subtitle).font(.subheadline).foregroundStyle(.inkSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A fact: its name on the left, the value on the right.
struct InspectorFact: View {
    var label: String
    var value: String?

    init(_ label: String, _ value: String?) {
        self.label = label
        self.value = value
    }

    var body: some View {
        if let value {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(label).foregroundStyle(.inkSecondary)
                Spacer(minLength: 0)
                Text(value)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(3)
                    .truncationMode(.middle)
            }
            .font(.subheadline)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct SingleFileInspector: View {
    var store: FileBrowserStore
    var item: RemoteFile
    @State private var preview: NSImage?
    @State private var isMeasuring = false

    var body: some View {
        Group {
            if let preview {
                Image(nsImage: preview)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 6))
            } else {
                RemoteFileGlyph(item: item, size: 96)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 116)
        .accessibilityHidden(true)
        .task(id: item.id) {
            preview = nil
            if item.hasThumbnail, let data = await store.thumbnail(for: item, size: "medium"), !Task.isCancelled { preview = NSImage(data: data) }
        }

        InspectorTitle(title: item.name, subtitle: subtitle)

        InspectorSection(title: "Information") {
            if item.isDirectory { folderSize }
            InspectorFact("Created", date(item.created))
            InspectorFact("Modified", date(item.modified))
            InspectorFact("Owner", item.owner)
            InspectorFact("Group", item.group)
            InspectorFact("Permissions", item.permissionString)
            InspectorFact("Where", item.parentPath == RemotePath.root ? "Shared Folders" : item.parentPath)
        }
    }

    private var subtitle: String {
        if item.isDirectory { return item.isShare ? "Shared folder" : "Folder" }
        return item.size.map { "\(item.kind), \(Format.bytes($0))" } ?? item.kind
    }

    /// Adding up a folder can take the NAS a while, so it's done when asked.
    @ViewBuilder
    private var folderSize: some View {
        if let size = store.folderSizes[item.path] {
            InspectorFact("Size", Format.bytes(size.bytes))
            InspectorFact("Contains", "\(size.files.formatted()) files, \(size.folders.formatted()) folders")
        } else if store.canMeasureFolders {
            HStack {
                Text("Size").foregroundStyle(.inkSecondary)
                Spacer()
                if isMeasuring {
                    ProgressView().controlSize(.mini)
                } else {
                    Button("Calculate") { isMeasuring = true }.buttonStyle(.link)
                }
            }
            .font(.subheadline)
            .task(id: isMeasuring) {
                guard isMeasuring else { return }
                await store.measureFolder(item.path)
                isMeasuring = false
            }
            .onChange(of: item.id) { isMeasuring = false }
        }
    }

    private func date(_ date: Date?) -> String? { date?.formatted(date: .abbreviated, time: .shortened) }
}

private struct MultipleSelectionInspector: View {
    var items: [RemoteFile]

    var body: some View {
        let files = items.filter { !$0.isDirectory }
        let folders = items.count - files.count
        let sizes = files.compactMap(\.size)
        ZStack {
            ForEach(Array(items.prefix(3).enumerated()), id: \.element.id) { index, item in
                RemoteFileGlyph(item: item, size: 72).offset(x: CGFloat(index - 1) * 24, y: CGFloat(index - 1) * 8)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 116)
        .accessibilityHidden(true)
        InspectorTitle(title: "\(items.count) items", subtitle: "Selected")
        InspectorSection(title: "Information") {
            InspectorFact("Files", files.isEmpty ? nil : files.count.formatted())
            InspectorFact("Folders", folders == 0 ? nil : folders.formatted())
            InspectorFact(folders > 0 ? "Size of files" : "Size", sizes.isEmpty ? nil : Format.bytes(sizes.reduce(0, +)))
        }
    }
}

private struct FolderSummary: View {
    var store: FileBrowserStore

    var body: some View {
        FolderGlyph(size: 96)
            .frame(maxWidth: .infinity)
            .frame(height: 116)
            .accessibilityHidden(true)
        InspectorTitle(title: store.currentName, subtitle: store.isAtRoot ? "On \(store.connection.profile.displayName)" : "Folder")
        InspectorSection(title: "Information") {
            InspectorFact("Items", store.hasLoadedOnce ? (store.paging.total ?? store.items.count).formatted() : nil)
            InspectorFact("Available", store.freeBytes.map { Format.bytes($0) })
            InspectorFact("Path", store.isAtRoot ? nil : store.currentPath)
        }
    }
}
