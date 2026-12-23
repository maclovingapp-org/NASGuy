import SwiftUI

/// The Settings window: search and the categories down the left, the selected
/// page beside them.
struct SettingsView: View {
    @State private var category = SettingsCategory.general
    @State private var query = ""
    @State private var highlighted: SettingsItem?
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(category: $category, query: $query, searchFocused: $searchFocused, open: open)
                .padding(.top, Metrics.trafficLightsInset)
                .padding([.horizontal, .bottom], 12)
                .frame(width: 210)
                .background(SidebarMaterial())
            Divider()
            Group {
                switch category {
                case .general: GeneralSettingsView()
                case .connections: ConnectionsSettingsView()
                case .privacy: PrivacySettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Instrument.card)
        }
        .environment(\.highlightedSetting, highlighted)
        .ignoresSafeArea()
        .frame(width: 820, height: 580)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // ⌘F searches Settings while its window is in front.
        .focusedSceneValue(\.sectionActions, SectionActions(find: { searchFocused = true }))
        .task(id: highlighted) {
            guard highlighted != nil else { return }
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { highlighted = nil }
        }
        .onAppear {
            #if DEBUG
            let defaults = UserDefaults.standard
            if let requested = defaults.string(forKey: "NASGuySettingsTab").flatMap(SettingsCategory.init) { category = requested }
            if let requested = defaults.string(forKey: "NASGuySettingsSearch") { query = requested }
            if let requested = defaults.string(forKey: "NASGuySettingsOpen").flatMap(SettingsItem.init) { open(requested) }
            #endif
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings")
    }

    /// Opens a search result on its page. The search stays, so the next
    /// result is one click away.
    private func open(_ item: SettingsItem) {
        category = item.category
        highlighted = item
    }
}

/// A Settings page: a title and its groups, scrolling if needed.
private struct SettingsPage<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollsToHighlightedSetting()
    }
}

struct GeneralSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var settings = store.settings
        SettingsPage(title: "General") {
            InstrumentSection {
                InstrumentRow("Appearance") {
                    InstrumentPicker(title: "Appearance", options: AppearanceMode.allCases.map { ($0, $0.title) }, selection: $settings.appearance)
                }
                .settingsAnchor(.appearance)
                InstrumentRowDivider()
                Toggle("Reopen the last connection at launch", isOn: $settings.reopenLastConnection)
                    .settingsAnchor(.reopenConnection)
                InstrumentRowDivider()
                InstrumentRow("Files opens at") {
                    InstrumentPicker(title: "Files opens at", options: FilesStartLocation.allCases.map { ($0, $0.title) },
                                     selection: $settings.filesStartLocation)
                }
                .settingsAnchor(.startLocation)
                InstrumentRowDivider()
                Toggle("Show folders before files", isOn: $settings.foldersFirst)
                    .settingsAnchor(.foldersFirst)
            }
            InstrumentSection("Transfers") {
                InstrumentStepper(title: "Simultaneous transfers", value: $settings.transferConcurrency, range: TransferCoordinator.limitRange)
                    .frame(minHeight: 32)
                    .onChange(of: settings.transferConcurrency) { _, value in store.transfers.setLimit(value) }
                    .settingsAnchor(.simultaneousTransfers)
                InstrumentRowDivider()
                Toggle("Keep file modification dates when uploading", isOn: $settings.preserveModificationDates)
                    .settingsAnchor(.modificationDates)
                InstrumentRowDivider()
                InstrumentRow("Download to") {
                    HStack(spacing: 8) {
                        Text(settings.defaultDownloadFolderPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Ask each time")
                            .foregroundStyle(.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Choose…") {
                            Task {
                                if let url = await FilePanelBridge.chooseFolder(title: "Choose a Default Download Folder", prompt: "Choose") {
                                    store.environment.bookmarks.remember(url)
                                    settings.defaultDownloadFolderPath = url.standardizedFileURL.path
                                }
                            }
                        }
                        if settings.defaultDownloadFolderPath != nil {
                            Button("Ask Each Time") {
                                if let path = settings.defaultDownloadFolderPath { store.environment.bookmarks.forget(path: path) }
                                settings.defaultDownloadFolderPath = nil
                            }
                        }
                    }
                }
                .settingsAnchor(.downloadFolder)
            }
            InstrumentSection("Downloads") {
                Toggle("Confirm before removing completed download tasks", isOn: $settings.confirmDeleteCompletedDownloads)
                    .settingsAnchor(.confirmRemoval)
            }
            InstrumentSection("Display") {
                InstrumentRow("Byte units") {
                    InstrumentPicker(title: "Byte units", options: ByteUnitStyle.allCases.map { ($0, $0.title) }, selection: $settings.byteStyle)
                }
                .settingsAnchor(.byteUnits)
            }
            // The shared About window has no room for it, so the
            // independence statement lives here (and in onboarding).
            Text("NAS Guy is an independent application and is not affiliated with or endorsed by Synology Inc. Synology, DSM, and QuickConnect are trademarks of Synology Inc.")
                .font(.ui(.callout))
                .foregroundStyle(.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
                .accessibilityIdentifier("synology-disclaimer")
        }
    }
}

/// Saved NAS profiles with per-profile secrets management.
struct ConnectionsSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var selection: UUID?
    @State private var alert: InstrumentAlert?
    @State private var testFlow: ConnectionFlow?

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Connections")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(store.connections.profiles) { profile in
                            ProfileRow(profile: profile, isActive: profile.id == store.activeProfileID, isSelected: selection == profile.id) {
                                selection = profile.id
                            }
                        }
                    }
                    .padding(6)
                }
                .instrumentCard()
                HStack(spacing: 8) {
                    Button { store.presentAddConnection() } label: { LineIcon("plus") }
                        .buttonStyle(.borderless)
                        .instrumentHelp("Add Connection")
                        .accessibilityLabel("Add connection")
                    Button {
                        if let profile = store.connections.profile(selection) { alert = removeAlert(profile) }
                    } label: { LineIcon("minus") }
                        .buttonStyle(.borderless)
                        .disabled(selection == nil)
                        .instrumentHelp("Remove Connection")
                        .accessibilityLabel("Remove connection")
                    Spacer()
                }
            }
            .frame(width: 200)
            .padding([.leading, .vertical], 20)

            if let profile = store.connections.profile(selection) {
                ProfileEditor(profile: profile, testFlow: $testFlow, onRemove: { alert = removeAlert(profile) })
                    .id(profile.id)
            } else {
                InstrumentEmptyState("No Connection Selected", systemImage: "server.rack",
                                       description: Text(store.connections.profiles.isEmpty ? "Add a NAS to get started." : "Select a saved NAS."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { selection = selection ?? store.activeProfileID ?? store.connections.profiles.first?.id }
        .instrumentAlert($alert)
        .instrumentSheet(item: $testFlow) { flow in
            ConnectionSheet(flow: flow)
                .nasGuySheet()
                .environment(store)
        }
    }

    private func removeAlert(_ profile: NASProfile) -> InstrumentAlert {
        InstrumentAlert(title: "Remove “\(profile.displayName)”?",
                        message: "NAS Guy signs out, then removes the saved password, trusted-device token, certificate pin, and settings for this NAS from this Mac. Nothing on the NAS is changed.",
                        actions: [.cancel(), .destructive("Remove") {
                            store.removeProfile(profile.id)
                            selection = store.connections.profiles.first?.id
                        }])
    }
}

/// A saved NAS in the Connections list.
private struct ProfileRow: View {
    var profile: NASProfile
    var isActive: Bool
    var isSelected: Bool
    var select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 8) {
                LineIcon("server.rack")
                    .iconSize(13)
                    .foregroundStyle(isActive || isSelected ? Instrument.ink : Instrument.ink3)
                    .frame(width: 18)
                Text(profile.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if isActive {
                    Circle().fill(Palette.success).frame(width: 7, height: 7).accessibilityLabel("Active")
                }
            }
            .foregroundStyle(Instrument.ink)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(isSelected ? Instrument.selectedRow : .clear, in: .rect(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ProfileEditor: View {
    @Environment(AppStore.self) private var store
    @State var profile: NASProfile
    @Binding var testFlow: ConnectionFlow?
    var onRemove: () -> Void
    @State private var saved = true

    var body: some View {
        let id = profile.id
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                InstrumentSection {
                    editRow("Name") { TextField("Name", text: $profile.displayName).labelsHidden() }
                        .settingsAnchor(.savedConnections)
                    InstrumentRowDivider()
                    InstrumentRow("Method", value: profile.method.title)
                    InstrumentRowDivider()
                    editRow(profile.method.addressLabel) { TextField(profile.method.addressLabel, text: $profile.address).labelsHidden() }
                    if profile.method.usesPort {
                        InstrumentRowDivider()
                        editRow(profile.allowInsecureHTTP ? "HTTP port" : "HTTPS port", width: 100) {
                            TextField("Port", value: $profile.port, format: .number.grouping(.never)).labelsHidden()
                        }
                    }
                    InstrumentRowDivider()
                    InstrumentRow("Username", value: profile.username)
                    if profile.allowInsecureHTTP {
                        InstrumentRowDivider()
                        Label("Uses unencrypted HTTP", icon: "exclamationmark.shield")
                            .foregroundStyle(Palette.critical)
                            .padding(.vertical, 7)
                    }
                }
                HStack(spacing: 10) {
                    Spacer()
                    Button("Save Changes") { save() }
                        .disabled(saved || !isValid)
                    Button("Test Connection…") {
                        save()
                        let flow = store.connections.makeFlow(purpose: .test(id), draft: ConnectionDraft(profile: profile))
                        testFlow = flow
                        flow.connect()
                    }
                    .buttonStyle(PillButtonStyle(kind: .primary, height: 28))
                }
                InstrumentSection("Security", footer: store.connections.hasPin(id)
                                  ? "If the NAS’s certificate changes, NAS Guy will block the connection and show both fingerprints so you can decide." : nil) {
                    secretRow(title: "Password",
                              status: store.connections.hasStoredPassword(id) ? "Saved in Keychain" : (profile.rememberPassword ? "Not saved yet" : "Not saved"),
                              action: store.connections.hasStoredPassword(id) ? "Forget Password" : nil) {
                        store.connections.forgetPassword(id)
                    }
                    .settingsAnchor(.password)
                    InstrumentRowDivider()
                    secretRow(title: "Trusted device",
                              status: store.connections.hasDeviceToken(id) ? "This Mac is trusted by DSM" : "Not trusted",
                              action: store.connections.hasDeviceToken(id) ? "Remove Token" : nil) {
                        store.connections.removeDeviceToken(id)
                    }
                    .settingsAnchor(.trustedDevice)
                    InstrumentRowDivider()
                    secretRow(title: "Certificate",
                              status: store.connections.hasPin(id) ? "A specific certificate is pinned" : "Uses system trust",
                              action: store.connections.hasPin(id) ? "Remove Pin" : nil) {
                        store.connections.removePin(id)
                    }
                    .settingsAnchor(.certificate)
                }
                InstrumentSection("History") {
                    // Read live values; the editable copy above may predate the latest connection.
                    let live = store.connections.profile(id)
                    InstrumentRow("Last connected", value: live?.lastConnectedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Never")
                    if let route = live?.lastRoute {
                        InstrumentRowDivider()
                        InstrumentRow("Last route", value: route.title)
                    }
                }
                Button("Remove Connection…", role: .destructive, action: onRemove)
            }
            .padding(20)
        }
        .scrollsToHighlightedSetting()
        .onChange(of: profile) { saved = false }
    }

    private func editRow<Field: View>(_ title: String, width: CGFloat = 260, @ViewBuilder field: () -> Field) -> some View {
        HStack(spacing: 12) {
            Text(title).fixedSize()
            Spacer(minLength: 12)
            field().frame(maxWidth: width)
        }
        .padding(.vertical, 4)
    }

    private var isValid: Bool {
        !profile.displayName.trimmingCharacters(in: .whitespaces).isEmpty
            && ProfileValidation.addressIssue(profile.address, method: profile.method) == nil
            && ProfileValidation.portIssue(profile.port) == nil
    }

    private func save() {
        guard isValid else { return }
        var updated = profile
        updated.address = NASProfile.normalize(address: profile.address, method: profile.method)
        updated.displayName = profile.displayName.trimmingCharacters(in: .whitespaces)
        store.connections.upsert(updated)
        Task { await store.environment.router.invalidate(profileID: updated.id) }
        saved = true
    }

    private func secretRow(title: String, status: String, action: String?, perform: @escaping () -> Void) -> some View {
        InstrumentRow(title) {
            HStack(spacing: 10) {
                Text(status).foregroundStyle(.inkSecondary)
                if let action {
                    Button(action, action: perform).fixedSize()
                }
            }
        }
    }
}

struct PrivacySettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var exportResult: String?
    @State private var alert: InstrumentAlert?

    var body: some View {
        @Bindable var settings = store.settings
        SettingsPage(title: "Privacy & Diagnostics") {
            HStack(alignment: .top, spacing: 12) {
                LineIcon("lock.shield")
                    .iconSize(16)
                    .foregroundStyle(Instrument.ink)
                    .frame(width: 38, height: 38)
                    .background(Instrument.well, in: .rect(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Local-only by design").font(.ui(.headline))
                    Text("NAS Guy talks only to your NAS and, for QuickConnect IDs, to Synology’s QuickConnect directory. There’s no NAS Guy account, no analytics, no advertising, and nothing is uploaded anywhere else. Passwords, trusted-device tokens, and certificate pins are stored in your Keychain.")
                        .font(.ui(.callout))
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .instrumentCard()
            InstrumentSection("Data on This Mac") {
                InstrumentRow("Application data") {
                    Button("Reveal in Finder") { FilePanelBridge.reveal(store.environment.dataDirectory) }
                }
                .settingsAnchor(.appData)
                InstrumentRowDivider()
                InstrumentRow("Transfer history") {
                    HStack(spacing: 10) {
                        Text("^[\(store.transfers.history.count) entry](inflect: true)")
                        Button("Clear…") { alert = clearAlert }
                            .disabled(store.transfers.history.isEmpty)
                            .accessibilityLabel("Clear Transfer History")
                    }
                }
                .settingsAnchor(.transferHistory)
            }
            InstrumentSection("Diagnostics",
                              footer: "Exported diagnostics remove usernames, hostnames, IP addresses, QuickConnect IDs, serial numbers, paths, file names, share links, and all tokens.") {
                InstrumentRow("Logging for this session") {
                    InstrumentPicker(title: "Logging for this session", options: DiagnosticLevel.allCases.map { ($0, $0.title) },
                                     selection: $settings.diagnosticLevel)
                }
                .settingsAnchor(.logging)
                InstrumentRowDivider()
                InstrumentRow("Redacted report") {
                    HStack(spacing: 10) {
                        if let exportResult { Text(exportResult) }
                        Button("Export…", action: exportDiagnostics)
                            .accessibilityLabel("Export Redacted Diagnostics")
                    }
                }
                .settingsAnchor(.exportDiagnostics)
            }
        }
        .instrumentAlert($alert)
    }

    private func exportDiagnostics() {
        Task {
            let report = await store.diagnosticsReport()
            let saved = await FilePanelBridge.save(text: report, suggestedName: "NAS Guy Diagnostics.txt")
            exportResult = saved ? "Exported" : nil
        }
    }

    private var clearAlert: InstrumentAlert {
        InstrumentAlert(title: "Clear transfer history?",
                        message: "This removes the list of past uploads and downloads from this Mac. Files aren’t affected.",
                        actions: [.cancel(), .destructive("Clear") { store.transfers.clearHistory() }])
    }
}
