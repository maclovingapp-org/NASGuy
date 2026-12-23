import SwiftUI

/// Download Station's speed limits, schedule and default folder. These belong to
/// the NAS, so they apply to everyone who uses it.
struct DownloadSettingsSheet: View {
    @Bindable var store: DownloadStore
    @Environment(\.instrumentDismiss) private var dismiss
    @State private var draft = DownloadServerSettings()
    @State private var isReady = false
    @State private var isSaving = false
    @State private var isChoosingFolder = false
    @State private var error: ErrorPresentation?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: "Download Station Settings", message: "Saved on \(store.connection.profile.displayName), for everyone who uses it.",
                        symbol: "gauge.with.dots.needle.50percent")
            InstrumentSection("Speed Limits", footer: "In KB/s. 0 means no limit.") {
                LimitRow(title: "BitTorrent download", value: $draft.torrentDownloadLimit)
                InstrumentRowDivider()
                LimitRow(title: "BitTorrent upload", value: $draft.torrentUploadLimit)
                InstrumentRowDivider()
                LimitRow(title: "Web and FTP download", value: $draft.webDownloadLimit)
            }
            InstrumentSection("Downloads", footer: draft.usesSchedule == nil ? nil : "The hours are set in Download Station in DSM.") {
                InstrumentRow("Default folder") {
                    HStack {
                        Text(draft.defaultDestination.isEmpty ? "Not set" : draft.defaultDestination).truncationMode(.middle)
                        if store.connection.capabilities.files.isAvailable { Button("Choose…") { isChoosingFolder = true } }
                    }
                }
                if let usesSchedule = Binding($draft.usesSchedule) {
                    InstrumentRowDivider()
                    Toggle("Only download during scheduled hours", isOn: usesSchedule)
                }
            }
            if let error { InlineError(presentation: error) }
            HStack {
                if !isReady || isSaving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(PillButtonStyle(kind: .primary, height: 28))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isReady || isSaving)
            }
        }
        .disabled(!isReady)
        .padding(19)
        .frame(width: 460)
        .task {
            await store.loadSettings()
            if let settings = store.serverSettings { draft = settings; isReady = true } else { dismiss() }
        }
        .instrumentSheet(isPresented: $isChoosingFolder) {
            RemoteFolderPicker(files: store.connection.files, title: "Choose the Default Folder", actionTitle: "Choose",
                               startPath: draft.defaultDestination.isEmpty ? RemotePath.root : "/" + draft.defaultDestination) { path in
                draft.defaultDestination = String(path.drop { $0 == "/" })
                isChoosingFolder = false
            } onCancel: { isChoosingFolder = false }
        }
    }

    private func save() {
        isSaving = true
        Task {
            error = await store.saveSettings(draft)
            isSaving = false
            if error == nil { dismiss() }
        }
    }
}

private struct LimitRow: View {
    var title: String
    @Binding var value: Int

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: $value, format: .number.grouping(.never))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 84)
            Stepper(title, value: $value, in: 0...1_000_000, step: 100).labelsHidden()
        }
        .frame(minHeight: 34)
    }
}
