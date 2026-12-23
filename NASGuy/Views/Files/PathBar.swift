import SwiftUI

/// The path bar along the bottom, as in Finder: every enclosing folder with its
/// icon. Click one to go there, or drop items on it to move them up.
struct PathBar: View {
    @Bindable var store: FileBrowserStore

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                let crumbs = RemotePath.breadcrumbs(store.currentPath)
                ForEach(Array(crumbs.enumerated()), id: \.element.path) { index, crumb in
                    if index > 0 {
                        LineIcon("chevron.right", size: 8).foregroundStyle(.inkTertiary).accessibilityHidden(true)
                    }
                    Crumb(store: store, path: crumb.path, name: index == 0 ? store.connection.profile.displayName : crumb.name,
                          isRoot: index == 0, isLast: index == crumbs.count - 1)
                }
                if store.selection.count == 1, let item = store.selectedItems.first, !store.isSearchActive {
                    LineIcon("chevron.right", size: 8).foregroundStyle(.inkTertiary).accessibilityHidden(true)
                    HStack(spacing: 4) {
                        RemoteFileGlyph(item: item, size: 16)
                        Text(item.name).lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                }
            }
            .font(.subheadline)
            .padding(.horizontal, Metrics.contentInset - 4)
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.leading)
        .frame(height: 26)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Path")
        .accessibilityIdentifier("path-bar")
    }
}

private struct Crumb: View {
    var store: FileBrowserStore
    var path: String
    var name: String
    var isRoot: Bool
    var isLast: Bool

    var body: some View {
        Button { store.navigate(to: path) } label: {
            HStack(spacing: 4) {
                if isRoot { LineIcon("externaldrive.connected.to.line.below", size: 11) } else { FolderGlyph(size: 16) }
                Text(name).lineLimit(1)
            }
            .foregroundStyle(isLast ? InkStyle.ink : InkStyle.inkSecondary)
            .padding(.horizontal, 4)
            .frame(height: 20)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .folderDropTarget(isRoot || isLast ? nil : path, store: store, cornerRadius: 5)
        .contextMenu {
            Button("Open in New Tab") { store.openTab(path) }
            if !isRoot { Button("Add to Sidebar") { store.addFavorites([path]) } }
        }
        .help(path)
        .accessibilityAddTraits(isLast ? .isSelected : [])
    }
}
