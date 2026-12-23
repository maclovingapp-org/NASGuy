import SwiftUI

/// A checkbox without a visible label, as in lists. `.mixed` shows a dash.
struct InstrumentCheckbox: View {
    enum Value { case on, off, mixed }
    var value: Value
    var label: String
    var action: () -> Void

    var body: some View {
        let toggled = Binding(get: { value == .on }, set: { _ in action() })
        Group {
            if value == .mixed {
                Toggle(sources: [.constant(true), toggled], isOn: \.self) { Text(label) }
            } else {
                Toggle(label, isOn: toggled)
            }
        }
        .toggleStyle(.checkbox)
        .labelsHidden()
    }
}
