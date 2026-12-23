import AppKit
import SwiftUI

/// Creates share links with the options the negotiated API supports, then
/// shows the links with copy buttons. Links are never logged or saved.
struct ShareLinkSheet: View {
    @Bindable var store: FileBrowserStore
    @Environment(\.instrumentDismiss) private var dismiss
    @State private var usePassword = false
    @State private var password = ""
    @State private var useExpiry = false
    @State private var expiryDays = 7
    @State private var copiedID: String?

    var body: some View {
        if let request = store.shareRequest {
            VStack(alignment: .leading, spacing: 14) {
                SheetHeader(title: request.links.isEmpty ? "Create Share Link" : "Share Link Ready", message: subtitle(request), symbol: "link")

                if request.links.isEmpty {
                    InstrumentSection {
                        if request.options.supportsPassword {
                            Toggle("Require a password", isOn: $usePassword)
                                .padding(.vertical, 6)
                            if usePassword {
                                SecureField("Password", text: $password)
                                    .padding(.bottom, 8)
                            }
                        }
                        if request.options.supportsPassword, request.options.supportsExpiry { InstrumentRowDivider() }
                        if request.options.supportsExpiry {
                            Toggle("Expire the link", isOn: $useExpiry)
                                .padding(.vertical, 6)
                            if useExpiry {
                                InstrumentStepper(title: "Expires after \(expiryDays) day\(expiryDays == 1 ? "" : "s"), on \(expiry.formatted(date: .abbreviated, time: .omitted))",
                                                  value: $expiryDays, range: 1...365)
                                    .padding(.bottom, 8)
                            }
                        }
                        if !request.options.supportsMultipleItems, request.paths.count > 1 {
                            InstrumentRowDivider()
                            Text("This NAS creates one link at a time; only the first item will be shared.")
                                .font(.ui(.callout)).foregroundStyle(.inkSecondary)
                                .padding(.vertical, 6)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(request.links) { link in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(link.name).font(.ui(.body).weight(.medium)).lineLimit(1)
                                    Text(link.url.absoluteString)
                                        .font(.mono(.body))
                                        .foregroundStyle(.inkSecondary)
                                        .textSelection(.enabled)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Button(copiedID == link.id ? "Copied" : "Copy") { copy([link]) }
                                    .controlSize(.small)
                                    .accessibilityLabel("Copy link for \(link.name)")
                            }
                            .padding(10)
                            .background(Instrument.well, in: RoundedRectangle(cornerRadius: Instrument.tileRadius, style: .continuous))
                        }
                    }
                    Text("Anyone with a link can open it\(usePassword ? " with the password" : ""). NAS Guy doesn’t keep a copy of links; manage them in DSM.")
                        .font(.ui(.subheadline))
                        .foregroundStyle(.inkSecondary)
                }

                if let error = request.error {
                    InlineError(presentation: error)
                }

                HStack {
                    if !request.links.isEmpty, request.links.count > 1 {
                        Button("Copy All") { copy(request.links) }
                    }
                    Spacer()
                    Button(request.links.isEmpty ? "Cancel" : "Done") {
                        store.shareRequest = nil
                        dismiss()
                    }
                    .keyboardShortcut(request.links.isEmpty ? .cancelAction : .defaultAction)
                    if request.links.isEmpty {
                        Button {
                            store.createShareLinks(password: usePassword ? password : nil, expires: useExpiry ? expiry : nil)
                        } label: {
                            if request.isWorking { ProgressView().controlSize(.small) } else { Text("Create Link") }
                        }
                        .buttonStyle(PillButtonStyle(kind: .primary, height: 28))
                        .keyboardShortcut(.defaultAction)
                        .disabled(request.isWorking || (usePassword && password.isEmpty))
                        .accessibilityIdentifier("create-share-link")
                    }
                }
            }
            .padding(19)
            .frame(width: 480)
        }
    }

    /// The expiry date, `expiryDays` from today.
    private var expiry: Date {
        Calendar.current.date(byAdding: .day, value: expiryDays, to: .now) ?? .now
    }

    private func subtitle(_ request: ShareRequest) -> String {
        request.names.count == 1 ? request.names[0] : "\(request.names.count) items"
    }

    private func copy(_ links: [ShareLink]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(links.map(\.url.absoluteString).joined(separator: "\n"), forType: .string)
        copiedID = links.count == 1 ? links[0].id : nil
    }
}

/// Browses folders on the NAS to pick a destination (copy/move targets,
/// Download Station destinations).
struct RemoteFolderPicker: View {
    var files: FileStationService
    var title: String
    var actionTitle: String
    var startPath: String
    var excluded: Set<String> = []
    var onChoose: (String) -> Void
    var onCancel: () -> Void

    @State private var path = RemotePath.root
    @State private var folders: [RemoteFile] = []
    @State private var isLoading = false
    @State private var error: ErrorPresentation?
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.instrumentHeading)
            HStack(spacing: 8) {
                Button {
                    path = RemotePath.parent(of: path)
                } label: {
                    LineIcon("chevron.backward")
                }
                .buttonStyle(DotButtonStyle(size: 26))
                .disabled(path == RemotePath.root)
                .instrumentHelp("Enclosing Folder")
                .accessibilityLabel("Enclosing folder")
                Text(path == RemotePath.root ? "Shared Folders" : path)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .foregroundStyle(.inkSecondary)
                Spacer()
                if isLoading { ProgressView().controlSize(.small) }
            }
            FolderList(folders: folders, excluded: excluded, selection: $selection) { next in
                if !excluded.contains(next) { path = next }
            }
            .frame(height: 260)
            .clipShape(.rect(cornerRadius: Instrument.rowRadius))
            .overlay(RoundedRectangle(cornerRadius: Instrument.rowRadius).strokeBorder(Palette.hairline))
            .overlay {
                if let error { InstrumentEmptyState(error.title, systemImage: "exclamationmark.triangle", description: Text(error.message)) }
                else if !isLoading && folders.isEmpty { Text("No folders here").foregroundStyle(.inkSecondary) }
            }
            Text("Double-click a folder to open it.").font(.ui(.subheadline)).foregroundStyle(.inkSecondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(actionTitle) { onChoose(destination) }
                    .buttonStyle(PillButtonStyle(kind: .primary, height: 28))
                    .keyboardShortcut(.defaultAction)
                    .disabled(destination == RemotePath.root || excluded.contains(destination))
            }
        }
        .padding(17)
        .frame(width: 460)
        .onAppear { path = startPath }
        .task(id: path) { await load() }
        .nasGuySheet()
    }

    /// The selected folder, or the folder being shown.
    private var destination: String { selection ?? path }

    private func load() async {
        isLoading = true
        error = nil
        selection = nil
        defer { isLoading = false }
        do {
            if path == RemotePath.root {
                folders = try await files.listShares(offset: 0, limit: 500, sort: FileSort()).items
            } else {
                folders = try await files.list(folder: path, offset: 0, limit: 1000, sort: FileSort(), filter: .directories).items
            }
        } catch {
            let mapped = error.asDSMError
            if !mapped.isCancellation { self.error = mapped.presentation }
        }
    }
}

/// The folders in `RemoteFolderPicker`: click to select, double-click or
/// Return to open.
private struct FolderList: View {
    var folders: [RemoteFile]
    var excluded: Set<String>
    @Binding var selection: String?
    var open: (String) -> Void

    var body: some View {
        List(folders, selection: $selection) { folder in
            HStack(spacing: 6) {
                FolderGlyph(size: 18)
                Text(folder.name).lineLimit(1).truncationMode(.middle)
            }
            .foregroundStyle(excluded.contains(folder.path) ? .tertiary : .primary)
            .selectionDisabled(excluded.contains(folder.path))
            .tag(folder.path)
        }
        .listStyle(.bordered(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { paths in
            if let path = paths.first { open(path) }
        }
        .accessibilityLabel("Folders")
    }
}
