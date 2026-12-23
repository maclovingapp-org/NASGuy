import SwiftUI

// MARK: - Sheets, alerts and menus
//
// The system's own sheets, alerts, menus and help tags, behind small helpers
// that let a view describe an alert or a menu as data.

/// Closes the sheet or popover this view is shown in.
struct InstrumentDismissAction {
    fileprivate var action: () -> Void = {}
    func callAsFunction() { action() }
}

extension EnvironmentValues {
    @Entry var instrumentDismiss = InstrumentDismissAction()
}

extension View {
    func instrumentSheet<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                        @ViewBuilder content: @escaping () -> Content) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) {
            content().environment(\.instrumentDismiss, InstrumentDismissAction { isPresented.wrappedValue = false })
        }
    }

    func instrumentSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                                             @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        sheet(item: item, onDismiss: onDismiss) { value in
            content(value).environment(\.instrumentDismiss, InstrumentDismissAction { item.wrappedValue = nil })
        }
    }

    func instrumentHelp(_ text: String) -> some View { help(text) }
}

/// A short question or notice with up to three buttons.
struct InstrumentAlert: Identifiable {
    struct Action: Identifiable {
        enum Role { case `default`, cancel, destructive }
        var title: String
        var role: Role = .default
        /// An accessibility identifier for UI tests.
        var identifier: String?
        var action: () -> Void = {}
        var id: String { title }

        static func cancel(_ title: String = "Cancel", action: @escaping () -> Void = {}) -> Action {
            Action(title: title, role: .cancel, action: action)
        }
        static func destructive(_ title: String, identifier: String? = nil, action: @escaping () -> Void) -> Action {
            Action(title: title, role: .destructive, identifier: identifier, action: action)
        }

        fileprivate var buttonRole: ButtonRole? {
            switch role {
            case .default: nil
            case .cancel: .cancel
            case .destructive: .destructive
            }
        }
    }

    var title: String
    var message: String?
    /// Stable across redraws, so the alert keeps its place while shown.
    var id: String { title + "\u{1F}" + (message ?? "") }
    var actions: [Action]
}

extension View {
    /// Shows `alert` while it isn't nil.
    func instrumentAlert(_ alert: Binding<InstrumentAlert?>) -> some View {
        let shownID = alert.wrappedValue?.id
        return instrumentAlert(alert.wrappedValue, onDismiss: {
            // Only close the alert that was answered, not one an action put up.
            if alert.wrappedValue?.id == shownID { alert.wrappedValue = nil }
        })
    }

    /// Shows an alert derived from state elsewhere (a store's pending request).
    /// Its buttons change that state; `onDismiss` runs if it closes otherwise.
    func instrumentAlert(_ alert: InstrumentAlert?, onDismiss: @escaping () -> Void = {}) -> some View {
        self.alert(alert?.title ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { onDismiss() } }),
                   presenting: alert) { value in
            ForEach(value.actions) { action in
                Button(action.title, role: action.buttonRole, action: action.action)
                    .accessibilityIdentifier(action.identifier ?? action.title)
            }
        } message: { value in
            if let message = value.message { Text(message) }
        }
    }
}

/// One line in a menu described as data.
struct InstrumentMenuItem: Identifiable {
    enum Kind { case action, choice, divider, header }
    let id = UUID()
    var kind: Kind = .action
    var title: String = ""
    var symbol: String?
    var isChecked = false
    var isDestructive = false
    var isDisabled = false
    var action: () -> Void = {}

    static func button(_ title: String, symbol: String? = nil, destructive: Bool = false,
                       disabled: Bool = false, action: @escaping () -> Void) -> InstrumentMenuItem {
        InstrumentMenuItem(title: title, symbol: symbol, isDestructive: destructive, isDisabled: disabled, action: action)
    }

    /// A choice with a check mark when it's the current one.
    static func choice(_ title: String, checked: Bool, disabled: Bool = false, action: @escaping () -> Void) -> InstrumentMenuItem {
        InstrumentMenuItem(kind: .choice, title: title, isChecked: checked, isDisabled: disabled, action: action)
    }

    static var divider: InstrumentMenuItem { InstrumentMenuItem(kind: .divider) }

    static func header(_ title: String) -> InstrumentMenuItem { InstrumentMenuItem(kind: .header, title: title) }
}

/// A native menu built from items. Style its button with `.buttonStyle(...)`.
struct InstrumentMenu<Label: View>: View {
    var items: () -> [InstrumentMenuItem]
    @ViewBuilder var label: Label

    var body: some View {
        Menu {
            ForEach(items()) { item in
                switch item.kind {
                case .divider: Divider()
                case .header: Text(item.title)
                case .choice:
                    Toggle(item.title, isOn: Binding(get: { item.isChecked }, set: { _ in item.action() })).disabled(item.isDisabled)
                case .action:
                    Button(role: item.isDestructive ? .destructive : nil, action: item.action) {
                        if let symbol = item.symbol { SwiftUI.Label(item.title, systemImage: symbol) } else { Text(item.title) }
                    }
                    .disabled(item.isDisabled)
                }
            }
        } label: {
            label
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
    }
}
