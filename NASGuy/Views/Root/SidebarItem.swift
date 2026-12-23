import SwiftUI

/// One sidebar row: a 14 pt symbol in an 18 pt column, a 13 pt name and an
/// optional count. The chosen row sits on gray, as in Finder.
struct SidebarItem<Trailing: View>: View {
    var title: String
    var symbol: String
    var isSelected: Bool
    var symbolColor: Color = Instrument.accent
    /// The current area while one of its own rows is the chosen one: named in
    /// bold, without a second highlight.
    var isCurrentArea = false
    var action: () -> Void
    @ViewBuilder var trailing: Trailing
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                LineIcon(symbol, size: 14)
                    .foregroundStyle(symbolColor)
                    .frame(width: 18)
                Text(title).fontWeight(isCurrentArea ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                trailing
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(isSelected ? Instrument.pressed : (isHovered ? Instrument.well : .clear), in: .rect(cornerRadius: Instrument.rowRadius))
            .contentShape(.rect)
            .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 && isEnabled }
        .accessibilityAddTraits(isSelected || isCurrentArea ? .isSelected : [])
    }
}

extension SidebarItem where Trailing == EmptyView {
    init(title: String, symbol: String, isSelected: Bool, symbolColor: Color = Instrument.accent, action: @escaping () -> Void) {
        self.init(title: title, symbol: symbol, isSelected: isSelected, symbolColor: symbolColor, action: action) { EmptyView() }
    }
}

struct SidebarHeading: View {
    var title: String

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.inkSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .contentShape(.rect)
            .accessibilityAddTraits(.isHeader)
    }
}
