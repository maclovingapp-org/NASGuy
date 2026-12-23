import SwiftUI

/// Sort By, with the order under it.
struct SortMenu: View {
    @Bindable var store: FileBrowserStore

    var body: some View {
        Menu("Sort By", systemImage: "arrow.up.arrow.down") {
            Picker("Sort By", selection: $store.sort.field) {
                ForEach(FileSortField.menuChoices, id: \.self) { Text($0.menuTitle).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Picker("Order", selection: $store.sort.ascending) {
                Text("Ascending").tag(true)
                Text("Descending").tag(false)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }
}
