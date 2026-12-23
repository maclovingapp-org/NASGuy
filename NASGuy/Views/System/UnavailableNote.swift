import SwiftUI

/// A calm explanation for missing or unauthorized information.
struct UnavailableNote: View {
    var title: String
    var message: String
    var symbol = "lock"

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            LineIcon(symbol).foregroundStyle(.inkSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(message).foregroundStyle(.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .instrumentCard()
        .accessibilityElement(children: .combine)
    }
}
