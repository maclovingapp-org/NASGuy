import SwiftUI

/// The left side of Settings: search on top, then the categories, or the
/// matching settings while there's something in the search field.
struct SettingsSidebar: View {
    @Binding var category: SettingsCategory
    @Binding var query: String
    var searchFocused: FocusState<Bool>.Binding
    var open: (SettingsItem) -> Void

    var body: some View {
        let isSearching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let results = SettingsItem.matching(query)
        VStack(alignment: .leading, spacing: 2) {
            SettingsSearchField(text: $query, focus: searchFocused) {
                if let first = results.first { open(first) }
            }
            .padding(.bottom, 12)
            if !isSearching {
                ForEach(SettingsCategory.allCases) { item in
                    SettingsSidebarRow(title: item.title, symbol: item.symbol, isSelected: category == item) { category = item }
                }
            } else if results.isEmpty {
                Text("No settings match “\(query)”.")
                    .font(.ui(.callout))
                    .foregroundStyle(Instrument.ink2)
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
                    .accessibilityIdentifier("settings-no-results")
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(results) { item in
                            SettingsSidebarRow(title: item.title, detail: item.category.title, symbol: item.category.symbol) { open(item) }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isSearching ? "Settings search results" : "Settings categories")
    }
}

private struct SettingsSearchField: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var submit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            LineIcon("magnifyingglass")
                .iconSize(13)
                .foregroundStyle(.inkSecondary)
                .accessibilityHidden(true)
            TextField("Search Settings", text: $text)
                .textFieldStyle(.plain)
                .font(.ui(.body))
                .focused(focus)
                .onSubmit(submit)
                .onExitCommand { text = "" }
                .accessibilityIdentifier("settings-search")
            if !text.isEmpty {
                Button { text = "" } label: { LineIcon("xmark.circle.fill").foregroundStyle(.inkSecondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Palette.fill, in: .capsule)
    }
}

/// A category, or a search result with its page underneath.
private struct SettingsSidebarRow: View {
    var title: String
    var detail: String?
    var symbol: String
    var isSelected = false
    var action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                LineIcon(symbol)
                    .iconSize(14)
                    .foregroundStyle(isSelected ? Instrument.ink : Instrument.ink2)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.ui(.body).weight(isSelected ? .medium : .regular))
                        .foregroundStyle(Instrument.ink)
                    if let detail {
                        Text(detail).font(.subheadline).foregroundStyle(Instrument.ink2)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: detail == nil ? 28 : 40)
            .background(isSelected ? Instrument.selectedRow : isHovered ? Palette.fill : .clear, in: .rect(cornerRadius: Instrument.rowRadius))
            .contentShape(.rect(cornerRadius: Instrument.rowRadius))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
