import SwiftUI
import UniformTypeIdentifiers

/// Adds one or more links (HTTP, HTTPS, FTP, magnet) and/or a `.torrent`
/// file to Download Station on the user's own NAS.
struct AddDownloadSheet: View {
    @Bindable var store: DownloadStore
    @Environment(AppStore.self) private var app
    @Environment(\.instrumentDismiss) private var dismiss
    @State private var text = ""
    @State private var torrent: URL?
    @State private var destination = ""
    @State private var startImmediately = true
    @State private var importing = false
    @State private var choosingFolder = false
    @State private var isSubmitting = false
    @State private var result: AddDownloadResult?
    @State private var torrentError: String?

    var body: some View {
        form
            .onAppear {
                // Start with whatever was dropped on the sidebar's drop zone.
                if let dropped = store.droppedTorrent { torrent = dropped }
                if !store.droppedLinks.isEmpty { text = store.droppedLinks }
                store.droppedTorrent = nil
                store.droppedLinks = ""
            }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeader(title: "Add Download", message: "Your NAS downloads these directly with Download Station.", symbol: "arrow.down.to.line")
                .padding(.bottom, 4)

            VStack(alignment: .leading, spacing: 6) {
                Text("Links").font(.ui(.body).weight(.medium))
                InstrumentTextEditor(text: $text, minHeight: 110, font: .mono(.body))
                    .frame(height: 110)
                    .autocorrectionDisabled()
                    .writingToolsBehavior(.disabled)
                    .accessibilityLabel("Links, one per line")
                    .accessibilityIdentifier("download-links")
                Text("One per line: HTTP, HTTPS, FTP, or magnet links.")
                    .font(.ui(.subheadline))
                    .foregroundStyle(.inkSecondary)
                if !parsed.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(parsed) { input in
                            HStack(spacing: 6) {
                                LineIcon(input.isValid ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(input.isValid ? Palette.success : Palette.critical)
                                Text(DownloadStore.displayName(for: input.text)).lineLimit(1).truncationMode(.middle)
                                Text("·").foregroundStyle(.inkTertiary)
                                Text(input.kind.title).foregroundStyle(input.isValid ? AnyShapeStyle(.inkSecondary) : AnyShapeStyle(Palette.critical))
                            }
                            .font(.ui(.subheadline))
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .accessibilityIdentifier("link-validation")
                }
            }

            HStack(spacing: 10) {
                Button {
                    importing = true
                } label: {
                    Label(torrent == nil ? "Add Torrent File…" : "Replace Torrent File…", icon: "doc.badge.plus")
                }
                if let torrent {
                    Label(torrent.lastPathComponent, icon: "doc")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .font(.ui(.body))
                    Button { self.torrent = nil } label: { LineIcon("xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.inkSecondary)
                        .accessibilityLabel("Remove torrent file")
                }
            }
            if let torrentError {
                Text(torrentError).font(.ui(.subheadline)).foregroundStyle(Palette.critical)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Destination").font(.ui(.body).weight(.medium))
                HStack {
                    TextField("Destination", text: $destination,
                              prompt: Text(store.defaultDestination.map { "Default (\($0))" } ?? "Download Station default"))
                        .labelsHidden()
                        .accessibilityIdentifier("download-destination")
                    if app.connection?.capabilities.files.isAvailable == true {
                        Button("Choose…") { choosingFolder = true }
                    }
                }
                Toggle(isOn: $startImmediately) {
                    Text("Start immediately")
                }
                if !startImmediately {
                    Text("New tasks are paused as soon as Download Station lists them.")
                        .font(.ui(.subheadline))
                        .foregroundStyle(.inkSecondary)
                }
            }

            if let result, !result.failed.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(result.succeeded.isEmpty ? "Nothing was added" : "\(result.succeeded.count) added, \(result.failed.count) failed")
                        .font(.ui(.body).weight(.medium))
                    ForEach(result.failed, id: \.source) { failure in
                        Text("\(failure.source): \(failure.message)")
                            .font(.ui(.subheadline))
                            .foregroundStyle(.inkSecondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.wash(Palette.critical), in: RoundedRectangle(cornerRadius: Instrument.tileRadius, style: .continuous))
                .accessibilityIdentifier("add-download-result")
            }

            HStack {
                Text("NAS Guy only sends what you enter to your own NAS.")
                    .font(.ui(.subheadline))
                    .foregroundStyle(.inkSecondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    submit()
                } label: {
                    if isSubmitting { ProgressView().controlSize(.small) } else { Text("Add") }
                }
                .buttonStyle(PillButtonStyle(kind: .primary, height: 28))
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
                .accessibilityIdentifier("submit-download")
            }
        }
        .padding(19)
        .frame(width: 540)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.torrent]) { outcome in
            torrentError = nil
            if case .success(let url) = outcome {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if Int64(size) > DownloadStationService.maximumTorrentSize {
                    torrentError = "That torrent file is larger than 10 MB, which isn’t a valid torrent."
                } else {
                    torrent = url
                }
            }
        }
        .instrumentSheet(isPresented: $choosingFolder) {
            if let files = app.connection?.files {
                RemoteFolderPicker(files: files, title: "Choose a Download Folder", actionTitle: "Choose",
                                   startPath: destination.isEmpty ? (store.defaultDestination.map { "/" + $0 } ?? RemotePath.root) : "/" + destination) { path in
                    destination = String(path.drop(while: { $0 == "/" }))
                    choosingFolder = false
                } onCancel: {
                    choosingFolder = false
                }
            }
        }
    }

    private var parsed: [DownloadSourceInput] { DownloadSourceInput.parse(text) }

    private var canSubmit: Bool {
        guard !isSubmitting, store.canAdd else { return false }
        let inputs = parsed
        if inputs.isEmpty { return torrent != nil }
        return inputs.allSatisfy(\.isValid)
    }

    private func submit() {
        guard canSubmit else { return }
        isSubmitting = true
        let links = parsed.map(\.text)
        let torrent = self.torrent
        let destination = self.destination
        Task {
            let outcome = await store.addDownloads(links: links, torrent: torrent, destination: destination.isEmpty ? nil : destination,
                                                   startImmediately: startImmediately)
            isSubmitting = false
            if outcome.failed.isEmpty {
                dismiss()
            } else {
                result = outcome
                // Keep only what failed so the user can fix and resubmit.
                let failedSources = Set(outcome.failed.map(\.source))
                text = links.filter { failedSources.contains(DownloadStore.displayName(for: $0)) }.joined(separator: "\n")
                if let torrent, !failedSources.contains(torrent.lastPathComponent) { self.torrent = nil }
            }
        }
    }
}
