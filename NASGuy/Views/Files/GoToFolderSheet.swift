import SwiftUI

/// Go to Folder (⇧⌘G): opens a typed path on the NAS.
struct GoToFolderSheet: View {
    var store: FileBrowserStore
    @Environment(\.instrumentDismiss) private var dismiss
    @State private var path = ""
    @State private var problem: String?
    @State private var isChecking = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Go to Folder").font(.instrumentHeading)
            TextField("Path", text: $path, prompt: Text("/Shared folder/Folder"))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(go)
                .accessibilityIdentifier("go-to-folder-path")
            if let problem { Text(problem).font(.subheadline).foregroundStyle(Palette.critical) }
            HStack {
                if isChecking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Go", action: go)
                    .buttonStyle(PillButtonStyle(kind: .primary, height: 28))
                    .keyboardShortcut(.defaultAction)
                    .disabled(isChecking || path.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(17)
        .frame(width: 440)
        .onAppear { path = store.currentPath }
        .focusOnAppear($focused)
    }

    private func go() {
        guard !isChecking else { return }
        isChecking = true
        Task {
            problem = await store.goTo(path: path)
            isChecking = false
            if problem == nil { dismiss() }
        }
    }
}
