import SwiftUI

/// The bar across the top of a section, inside the container: 36 pt Liquid
/// Glass capsules, 10 pt apart.
struct TopBar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 10) { content }
        }
        .frame(height: Metrics.barControlHeight)
        .padding(.horizontal, Metrics.contentInset)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        // The empty parts of the bar move the window, as a title bar does.
        .background {
            Color.clear
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .simultaneousGesture(TapGesture(count: 2).onEnded { NSApp.keyWindow?.doTitleBarDoubleClick() })
                .allowsWindowActivationEvents(true)
        }
    }
}

/// A section's title with a quieter second line.
struct BarTitle: View {
    var title: String
    var subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.headline)
            if !subtitle.isEmpty {
                Text(subtitle).font(.subheadline).foregroundStyle(.inkSecondary)
            }
        }
        .lineLimit(1)
        .padding(.leading, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Related bar buttons in one capsule.
struct BarGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .padding(.horizontal, 3)
            .frame(height: Metrics.barControlHeight)
            .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// A button inside a bar capsule.
struct BarButtonStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        HoverFill(isPressed: configuration.isPressed || isOn, radius: 15) {
            configuration.label
                .iconSize(14)
                .padding(.horizontal, 6)
                .frame(minWidth: 34, minHeight: 30)
        }
    }
}

/// An icon-only bar button.
struct BarIconButton: View {
    var title: String
    var symbol: String
    var isOn = false
    var action: () -> Void

    var body: some View {
        Button(action: action) { LineIcon(symbol).accessibilityLabel(title) }
            .buttonStyle(BarButtonStyle(isOn: isOn))
            .help(title)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A bar button that opens a menu.
struct BarMenu: View {
    var title: String
    var symbol: String
    var help: String
    var items: () -> [InstrumentMenuItem]

    var body: some View {
        InstrumentMenu(items: items) { LineIcon(symbol).accessibilityLabel(title) }
            .buttonStyle(BarButtonStyle())
            .fixedSize()
            .help(help)
    }
}

/// The search field. `trailing` holds an optional scope menu, shown while
/// there's something to search for.
struct BarSearchField<Trailing: View>: View {
    @Binding var text: String
    var prompt: String
    var focus: FocusState<Bool>.Binding
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 6) {
            LineIcon("magnifyingglass").foregroundStyle(.inkSecondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused(focus)
                .onExitCommand { if text.isEmpty { focus.wrappedValue = false } else { text = "" } }
                .accessibilityIdentifier("search-field")
            if !text.isEmpty {
                trailing
                Button { text = "" } label: { LineIcon("xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.inkTertiary)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Metrics.barControlHeight)
        .frame(minWidth: 130, idealWidth: 190, maxWidth: 190)
        .glassEffect(.regular, in: .capsule)
    }
}

extension BarSearchField where Trailing == EmptyView {
    init(text: Binding<String>, prompt: String, focus: FocusState<Bool>.Binding) {
        self.init(text: text, prompt: prompt, focus: focus) { EmptyView() }
    }
}
