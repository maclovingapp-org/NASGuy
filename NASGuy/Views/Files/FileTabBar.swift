import SwiftUI

/// Files tabs, as in Finder: equal-width tabs, shown once a second one is
/// opened. Each tab is also a drop target for its folder, and tabs reorder by
/// dragging.
struct FileTabBar: View {
    @Bindable var store: FileBrowserStore

    var body: some View {
        HStack(spacing: 4) {
            ForEach(store.tabs) { tab in
                FileTabItem(tab: tab, isActive: tab.id == store.activeTabID, store: store)
            }
            Button("New Tab", systemImage: "plus") { store.openTab() }
                .labelStyle(.iconOnly)
                .buttonStyle(DotButtonStyle(size: 26))
                .help("New Tab (⌘T)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabs")
    }
}

private struct FileTabItem: View {
    let tab: FileBrowserStore.FileTab
    var isActive: Bool
    var store: FileBrowserStore
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Button { store.closeTab(tab.id) } label: { LineIcon("xmark", size: 8) }
                .buttonStyle(.plain)
                .frame(width: 16, height: 16)
                .opacity(isHovered ? 1 : 0)
                .accessibilityLabel("Close \(tab.title)")
                .help("Close Tab")
            Text(tab.title)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
            Color.clear.frame(width: 16, height: 16)
        }
        .foregroundStyle(isActive ? Instrument.ink : Instrument.ink2)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 26)
        .background(isActive ? Instrument.pressed : (isHovered ? Instrument.well : .clear), in: .rect(cornerRadius: Instrument.rowRadius))
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .onTapGesture { store.selectTab(tab.id) }
        .draggable(tab.id.uuidString)
        .dropDestination(for: String.self) { ids, _ in
            guard let raw = ids.first, let id = UUID(uuidString: raw), store.tabs.contains(where: { $0.id == id }) else { return false }
            store.moveTab(id, before: tab.id)
            return true
        }
        .folderDropTarget(tab.path == RemotePath.root ? nil : tab.path, store: store) { store.selectTab(tab.id) }
        .help(tab.path)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.selectTab(tab.id) }
    }
}
