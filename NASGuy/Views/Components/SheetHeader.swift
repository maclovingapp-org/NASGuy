import SwiftUI

/// The top of every dialog: a symbol, the title, and a line or two of explanation.
struct SheetHeader<Accessory: View>: View {
    var title: String
    var message: String
    var symbol: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            LineIcon(symbol, size: 24)
                .foregroundStyle(Instrument.accent)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.instrumentHeading).accessibilityAddTraits(.isHeader)
                Text(message).foregroundStyle(Instrument.ink2)
                accessory.padding(.top, 4)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension SheetHeader where Accessory == EmptyView {
    init(title: String, message: String, symbol: String) {
        self.init(title: title, message: message, symbol: symbol) { EmptyView() }
    }
}
