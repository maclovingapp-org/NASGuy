import AppKit
import SwiftUI

/// Actions the focused section publishes to the menu bar. Menu items are
/// enabled only when the corresponding closure is present, so commands are
/// validated through focus rather than failing after the fact.
struct SectionActions {
    var newItemTitle = "New Folder"
    var newItem: (() -> Void)?
    var openItem: (() -> Void)?
    var upload: (() -> Void)?
    var find: (() -> Void)?
    var refresh: (() -> Void)?
    var rename: (() -> Void)?
    var quickLook: (() -> Void)?
    var download: (() -> Void)?
    var share: (() -> Void)?
    var goBack: (() -> Void)?
    var goForward: (() -> Void)?
    var goUp: (() -> Void)?
    var pause: (() -> Void)?
    var resume: (() -> Void)?
    var newTab: (() -> Void)?
    /// Present only while two or more Files tabs are open, so ⌘W closes the
    /// window otherwise.
    var closeTab: (() -> Void)?
    var nextTab: (() -> Void)?
    var previousTab: (() -> Void)?
    var getInfo: (() -> Void)?
    var duplicate: (() -> Void)?
    var compress: (() -> Void)?
    var extract: (() -> Void)?
    var newFolderWithSelection: (() -> Void)?
    var delete: (() -> Void)?
    var copyPath: (() -> Void)?
    var pasteMoving: (() -> Void)?
    var goToFolder: (() -> Void)?
    var isFiles = false
}

extension FocusedValues {
    @Entry var sectionActions: SectionActions?
}

struct AppCommands: Commands {
    let store: AppStore
    @FocusedValue(\.sectionActions) private var actions
    @Environment(\.openWindow) private var openWindow
    @AppStorage("files.viewMode") private var viewMode: FilesViewMode = .list
    @AppStorage("files.showsPathBar") private var showsPathBar = true

    var body: some Commands {
        // Brings the main window back after it was closed (the app keeps
        // running and connected), or to the front if it's open.
        CommandGroup(before: .windowList) {
            Button("NAS Guy") {
                MainWindow.show(using: openWindow)
                NSApp.activate()
            }
            .keyboardShortcut("0")
            Divider()
        }
        CommandGroup(replacing: .newItem) {
            Button(actions?.newItemTitle ?? "New Folder") { actions?.newItem?() }
                .keyboardShortcut("n", modifiers: actions?.isFiles == true ? [.command, .shift] : .command)
                .disabled(actions?.newItem == nil)
            if actions?.isFiles == true {
                Button("New Folder with Selection") { actions?.newFolderWithSelection?() }
                    .keyboardShortcut("n", modifiers: [.command, .control])
                    .disabled(actions?.newFolderWithSelection == nil)
            }
            if actions?.isFiles == true {
                Button("Open") { actions?.openItem?() }
                    .keyboardShortcut("o")
                    .disabled(actions?.openItem == nil)
                Button("Upload Files…") { actions?.upload?() }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                    .disabled(actions?.upload == nil)
            } else {
                Button("Open…") { actions?.openItem?() }
                    .keyboardShortcut("o")
                    .disabled(actions?.openItem == nil)
            }
            Button("New Tab") { actions?.newTab?() }
                .keyboardShortcut("t")
                .disabled(actions?.newTab == nil)
            if let closeTab = actions?.closeTab {
                Button("Close Tab") { closeTab() }
                    .keyboardShortcut("w")
            }
            Divider()
            Button("Add Connection…") { store.presentAddConnection() }
                .keyboardShortcut("k")
            Divider()
            Button("Get Info") { actions?.getInfo?() }
                .keyboardShortcut("i")
                .disabled(actions?.getInfo == nil)
            Button("Rename") { actions?.rename?() }
                .disabled(actions?.rename == nil)
            Button("Duplicate") { actions?.duplicate?() }
                .keyboardShortcut("d")
                .disabled(actions?.duplicate == nil)
            Button("Compress") { actions?.compress?() }
                .disabled(actions?.compress == nil)
            Button("Extract") { actions?.extract?() }
                .disabled(actions?.extract == nil)
            Button("Quick Look") { actions?.quickLook?() }
                .keyboardShortcut("y")
                .disabled(actions?.quickLook == nil)
            Divider()
            Button("Delete…") { actions?.delete?() }
                .keyboardShortcut(.delete)
                .disabled(actions?.delete == nil)
        }

        CommandGroup(after: .pasteboard) {
            Button("Move Items Here") { actions?.pasteMoving?() }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(actions?.pasteMoving == nil)
            Button("Copy Path") { actions?.copyPath?() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(actions?.copyPath == nil)
            Divider()
            Button("Find") { actions?.find?() }
                .keyboardShortcut("f")
                .disabled(actions?.find == nil)
        }

        // The sidebar is always visible: no Hide Sidebar command.
        CommandGroup(replacing: .sidebar) {}

        CommandGroup(before: .toolbar) {
            Picker("View Files", selection: $viewMode) {
                Text("as List").tag(FilesViewMode.list).keyboardShortcut("1", modifiers: [.command, .option])
                Text("as Icons").tag(FilesViewMode.grid).keyboardShortcut("2", modifiers: [.command, .option])
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Toggle("Show Path Bar", isOn: $showsPathBar)
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Divider()
            Button("Refresh") { actions?.refresh?() }
                .keyboardShortcut("r")
                .disabled(actions?.refresh == nil)
            Divider()
            ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { index, section in
                Button(section.title) { store.section = section }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                    .disabled(store.connection == nil)
            }
            Divider()
        }

        CommandMenu("Go") {
            Button("Back") { actions?.goBack?() }
                .keyboardShortcut("[")
                .disabled(actions?.goBack == nil)
            Button("Forward") { actions?.goForward?() }
                .keyboardShortcut("]")
                .disabled(actions?.goForward == nil)
            Button("Enclosing Folder") { actions?.goUp?() }
                .keyboardShortcut(.upArrow)
                .disabled(actions?.goUp == nil)
            Button("Go to Folder…") { actions?.goToFolder?() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(actions?.goToFolder == nil)
            Divider()
            Button("Show Next Tab") { actions?.nextTab?() }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(actions?.nextTab == nil)
            Button("Show Previous Tab") { actions?.previousTab?() }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(actions?.previousTab == nil)
        }

        CommandMenu("NAS") {
            Button("Download Selection…") { actions?.download?() }
                .keyboardShortcut("d", modifiers: [.command, .option])
                .disabled(actions?.download == nil)
            Button("Create Share Link…") { actions?.share?() }
                .disabled(actions?.share == nil)
            Divider()
            Button("Pause Selected Downloads") { actions?.pause?() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(actions?.pause == nil)
            Button("Resume Selected Downloads") { actions?.resume?() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(actions?.resume == nil)
            Divider()
            Menu("Connect To") {
                ForEach(store.connections.profiles) { profile in
                    Button(profile.displayName) { store.switchTo(profileID: profile.id) }
                }
            }
            .disabled(store.connections.profiles.isEmpty)
            Button("Reconnect") { store.reconnectActive() }
                .disabled(store.activeProfileID == nil)
            Button("Sign Out") { store.signOut() }
                .disabled(store.connection == nil)
        }
    }
}
