import AppKit
import SwiftUI

// MARK: - Controls
//
// Thin wrappers around the native controls, for the few places that need the
// same arrangement more than once.

/// A segmented choice.
struct InstrumentSegments<Value: Hashable>: View {
    var options: [(value: Value, title: String)]
    @Binding var selection: Value

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

/// A pop-up choice without a visible label.
struct InstrumentPicker<Value: Hashable>: View {
    var title: String
    var options: [(value: Value, title: String)]
    @Binding var selection: Value

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
    }
}

/// A multi-line text box.
struct InstrumentTextEditor: View {
    @Binding var text: String
    var minHeight: CGFloat = 90
    var font: Font = .body

    var body: some View {
        TextEditor(text: $text)
            .font(font)
            .scrollContentBackground(.hidden)
            .padding(.vertical, 5)
            .frame(minHeight: minHeight)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.hairline))
    }
}

/// A number with a label on the left and a native stepper on the right.
struct InstrumentStepper: View {
    var title: String
    @Binding var value: Int
    var range: ClosedRange<Int>

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer(minLength: 12)
            Text(value.formatted()).monospacedDigit().accessibilityHidden(true)
            Stepper(title, value: $value, in: range).labelsHidden()
        }
    }
}

// MARK: Forms

/// A setting's name on the left and a small native switch on the right.
struct RowToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 12)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .frame(minHeight: 32)
    }
}

/// A titled group of rows on a flat card, for Settings and the longer dialogs.
struct InstrumentSection<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title).font(.headline).padding(.leading, 12).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .toggleStyle(RowToggleStyle())
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .instrumentCard()
            if let footer {
                Text(footer)
                    .font(.subheadline)
                    .foregroundStyle(Instrument.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
            }
        }
    }
}

/// A label on the left and a control or value on the right.
struct InstrumentRow<Value: View>: View {
    var title: String
    @ViewBuilder var value: Value

    init(_ title: String, @ViewBuilder value: () -> Value) {
        self.title = title
        self.value = value()
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title).fixedSize()
            Spacer(minLength: 12)
            value.foregroundStyle(Instrument.ink2).lineLimit(1)
        }
        .frame(minHeight: 32)
        .accessibilityElement(children: .combine)
    }
}

extension InstrumentRow where Value == SelectableValue {
    init(_ title: String, value: String) {
        self.init(title) { SelectableValue(text: value) }
    }
}

/// A row value the user can select and copy.
struct SelectableValue: View {
    var text: String
    var body: some View { Text(text).textSelection(.enabled).multilineTextAlignment(.trailing) }
}

/// The hairline between rows.
struct InstrumentRowDivider: View {
    var body: some View { Divider() }
}

// MARK: Empty states

/// An empty or unavailable state: the system's own `ContentUnavailableView`.
struct InstrumentEmptyState<Title: View, Description: View, Actions: View>: View {
    var title: Title
    var description: Description
    var actions: Actions

    init(@ViewBuilder label: () -> Title, @ViewBuilder description: () -> Description = { EmptyView() },
         @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = label()
        self.description = description()
        self.actions = actions()
    }

    var body: some View {
        ContentUnavailableView { title.iconSize(34) } description: { description } actions: { HStack { actions } }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension InstrumentEmptyState where Title == Label<Text, LineIcon>, Description == Text?, Actions == EmptyView {
    init(_ title: String, systemImage: String, description: Text? = nil) {
        self.init(label: { Label(title, icon: systemImage) }, description: { description })
    }
}

extension InstrumentEmptyState where Title == Label<Text, LineIcon>, Description == Text, Actions == EmptyView {
    /// No search results for `text`.
    static func search(text: String) -> Self {
        InstrumentEmptyState(label: { Label("No results", icon: "magnifyingglass") },
                             description: { Text(text.isEmpty ? "Try a different search." : "Nothing matches “\(text)”. Check the spelling or try another search.") })
    }
}

// MARK: Focus

extension NSApplication {
    /// Whether the key window's keyboard focus is in a text field or text view.
    var isTypingInTextField: Bool { keyWindow?.firstResponder is NSText }
}

extension View {
    /// Moves keyboard focus here once the view is in its window. Views in a
    /// sheet appear a moment before they can take focus, so a plain `onAppear`
    /// is too early.
    func focusOnAppear(_ focus: FocusState<Bool>.Binding) -> some View {
        task {
            try? await Task.sleep(for: .milliseconds(80))
            focus.wrappedValue = true
        }
    }
}
