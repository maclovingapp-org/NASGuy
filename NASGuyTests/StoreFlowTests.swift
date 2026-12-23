import XCTest
@testable import NASGuy

/// End-to-end flows through the real stores against the fixture NAS:
/// onboarding, two-factor, certificate pinning, secrets, restart/shutdown,
/// polling, and offline recovery.
@MainActor
final class StoreFlowTests: XCTestCase {
    private func makeApp(_ mode: FixtureMode = .standard, onboarding: Bool = true) -> AppStore {
        var overrides = DebugOverrides()
        overrides.startAtOnboarding = onboarding
        return AppStore(environment: .fixture(mode: mode, overrides: overrides))
    }

    private func waitFor(_ timeout: TimeInterval = 8, _ condition: @MainActor @escaping () -> Bool) async -> Bool {
        await waitUntil(timeout: timeout) { await MainActor.run { condition() } }
    }

    func testOnboardingDirectConnectionReachesCapabilitySummary() async throws {
        let app = makeApp()
        app.start()
        let flow = try XCTUnwrap(app.onboardingFlow)
        flow.draft.address = "studio-nas.local"
        flow.draft.username = "admin"
        flow.draft.password = FixtureNAS.password
        flow.connect()
        let reached = await waitFor { if case .summary = flow.phase { return true }; return false }
        XCTAssertTrue(reached)
        XCTAssertTrue(ConnectionStep.allCases.allSatisfy { flow.completedSteps.contains($0) }, "every step was reported")
        XCTAssertEqual(flow.route, .local)
        flow.finish()
        XCTAssertNil(app.onboardingFlow)
        XCTAssertEqual(app.linkState, .connected)
        XCTAssertEqual(app.connections.profiles.count, 1)
        XCTAssertEqual(app.connections.profiles.first?.displayName, "Studio-nas")
        XCTAssertTrue(app.connections.hasStoredPassword(try XCTUnwrap(app.activeProfileID)))
        XCTAssertNotNil(app.files)
    }

    func testFormValidationPreventsConnecting() {
        let app = makeApp()
        app.start()
        let flow = app.onboardingFlow!
        flow.draft.address = "bad host!"
        flow.connect()
        XCTAssertEqual(flow.phase, .form)
        XCTAssertNotNil(flow.fieldIssues[.address])
        XCTAssertNotNil(flow.fieldIssues[.username])
        XCTAssertNotNil(flow.fieldIssues[.password])
    }

    func testHTTPRequiresExplicitConsentAndLocalAddress() {
        var draft = ConnectionDraft()
        draft.address = "example.synology.me"
        draft.username = "a"
        draft.password = "b"
        draft.allowInsecureHTTP = true
        XCTAssertEqual(draft.issues(requirePassword: true)[.insecure], ProfileValidation.Issue.insecureHTTPNotAcknowledged.message)
        draft.acknowledgedInsecureHTTP = true
        XCTAssertNotNil(draft.issues(requirePassword: true)[.insecure], "HTTP is only offered for local addresses")
        draft.address = "192.168.1.20"
        XCTAssertNil(draft.issues(requirePassword: true)[.insecure])
        XCTAssertEqual(draft.makeProfile(existing: nil).scheme, "http")
        draft.acknowledgedInsecureHTTP = false
        XCTAssertEqual(draft.makeProfile(existing: nil).scheme, "https", "never HTTP without consent")
    }

    func testTwoFactorFlowPreservesFormAndReportsInvalidCode() async throws {
        let app = makeApp()
        app.start()
        let flow = app.onboardingFlow!
        flow.draft.address = "studio-nas.local"
        flow.draft.username = "otp"
        flow.draft.password = FixtureNAS.password
        flow.draft.trustThisMac = true
        flow.connect()
        let asked = await waitFor { flow.phase == .verification }
        XCTAssertTrue(asked)
        flow.verificationCode = "000000"
        flow.submitVerificationCode()
        let rejected = await waitFor { flow.verificationError != nil && flow.phase == .verification }
        XCTAssertTrue(rejected)
        XCTAssertEqual(flow.draft.password, FixtureNAS.password, "the form isn't cleared by a bad code")
        XCTAssertEqual(flow.draft.username, "otp")
        flow.verificationCode = FixtureNAS.otpCode
        flow.submitVerificationCode()
        let connected = await waitFor { if case .summary = flow.phase { return true }; return false }
        XCTAssertTrue(connected)
        flow.finish()
        let id = try XCTUnwrap(app.activeProfileID)
        XCTAssertEqual(app.connections.deviceToken(for: id), FixtureNAS.deviceToken, "trusted-device token stored in the vault")
        app.connections.removeDeviceToken(id)
        XCTAssertNil(app.connections.deviceToken(for: id))
    }

    func testReturningFromVerificationKeepsCredentials() async throws {
        let app = makeApp()
        app.start()
        let flow = app.onboardingFlow!
        flow.draft.address = "studio-nas.local"
        flow.draft.username = "otp"
        flow.draft.password = FixtureNAS.password
        flow.connect()
        _ = await waitFor { flow.phase == .verification }
        flow.returnToForm()
        XCTAssertEqual(flow.phase, .form)
        XCTAssertEqual(flow.draft.password, FixtureNAS.password)
    }

    func testCertificateDecisionPinsForThisProfileOnly() async throws {
        let app = makeApp()
        app.start()
        let flow = app.onboardingFlow!
        flow.draft.address = FixtureNAS.selfSignedHost
        flow.draft.username = "admin"
        flow.draft.password = FixtureNAS.password
        flow.connect()
        let prompted = await waitFor { if case .certificate = flow.phase { return true }; return false }
        XCTAssertTrue(prompted)
        guard case .certificate(let prompt) = flow.phase else { return }
        XCTAssertEqual(prompt.info.sha256Fingerprint, FixtureNAS.certificate.sha256Fingerprint)
        XCTAssertFalse(prompt.isChange)
        XCTAssertNil(app.connections.pinnedFingerprint(for: flow.draft.profileID), "nothing pinned before the user decides")
        flow.trustCertificate()
        let connected = await waitFor { if case .summary = flow.phase { return true }; return false }
        XCTAssertTrue(connected)
        XCTAssertEqual(app.connections.pinnedFingerprint(for: flow.draft.profileID), FixtureNAS.certificate.sha256Fingerprint)
        XCTAssertNil(app.connections.pinnedFingerprint(for: UUID()), "pins are scoped to one profile")
    }

    func testChangedCertificateRequiresExplicitReplacement() async throws {
        let app = makeApp()
        app.start()
        let flow = app.onboardingFlow!
        app.connections.storePin("00:11:22", for: flow.draft.profileID)
        flow.draft.address = FixtureNAS.selfSignedHost
        flow.draft.username = "admin"
        flow.draft.password = FixtureNAS.password
        flow.connect()
        let prompted = await waitFor { if case .certificate(let prompt) = flow.phase { return prompt.isChange }; return false }
        XCTAssertTrue(prompted)
        guard case .certificate(let prompt) = flow.phase else { return }
        XCTAssertEqual(prompt.previousFingerprint, "00:11:22")
        XCTAssertEqual(app.connections.pinnedFingerprint(for: flow.draft.profileID), "00:11:22", "old pin untouched until approved")
    }

    func testRememberPasswordOffKeepsPasswordInMemoryOnly() async throws {
        let app = makeApp()
        app.start()
        let flow = app.onboardingFlow!
        flow.draft.address = "studio-nas.local"
        flow.draft.username = "admin"
        flow.draft.password = FixtureNAS.password
        flow.draft.rememberPassword = false
        flow.connect()
        _ = await waitFor { if case .summary = flow.phase { return true }; return false }
        flow.finish()
        let id = try XCTUnwrap(app.activeProfileID)
        XCTAssertFalse(app.connections.hasStoredPassword(id), "not written to the vault")
        XCTAssertNotNil(app.connections.password(for: id), "kept for this process")
        app.signOut()
        XCTAssertNil(app.connections.password(for: id), "cleared on sign-out")
    }

    func testRemovingAProfileRemovesSecretsAndMetadata() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        let connected = await waitFor { app.linkState == .connected }
        XCTAssertTrue(connected)
        let id = try XCTUnwrap(app.activeProfileID)
        app.connections.storePin("AA:BB", for: id)
        XCTAssertTrue(app.connections.hasStoredPassword(id))
        app.removeProfile(id)
        XCTAssertFalse(app.connections.hasStoredPassword(id))
        XCTAssertFalse(app.connections.hasPin(id))
        XCTAssertNil(app.connections.profile(id))
        XCTAssertEqual(app.linkState, .signedOut)
    }

    func testForgetThisUserSignsOutAndClearsTheAccountButKeepsTheNAS() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let id = try XCTUnwrap(app.activeProfileID)
        app.connections.storePin("AA:BB", for: id)
        try app.environment.vault.setString("device-token", item: .deviceToken, profileID: id)
        XCTAssertTrue(app.connections.hasStoredPassword(id))

        app.forgetUser(profileID: id)
        XCTAssertEqual(app.linkState, .signedOut)
        XCTAssertNil(app.connection)
        XCTAssertFalse(app.connections.hasStoredPassword(id))
        XCTAssertNil(app.connections.deviceToken(for: id))
        XCTAssertEqual(app.connections.profile(id)?.username, "", "the account is forgotten")
        XCTAssertNotNil(app.connections.profile(id), "the NAS stays in the list")
        XCTAssertTrue(app.connections.hasPin(id), "the certificate decision belongs to the NAS, not the user")
        let flow = try XCTUnwrap(app.sheetFlow, "asks which account to use instead")
        XCTAssertTrue(flow.draft.username.isEmpty)
        XCTAssertFalse(flow.hasSavedPassword)
    }

    func testRelaunchReconnectsToLastConnection() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        let connected = await waitFor { app.linkState == .connected }
        XCTAssertTrue(connected)
        XCTAssertEqual(app.activeProfile?.displayName, "Studio NAS")
        XCTAssertEqual(app.capabilities.files, .available)
    }

    func testOfflineNASLeavesAppUsableWithReconnect() async throws {
        let app = makeApp(.offline, onboarding: false)
        app.start()
        let offline = await waitFor { if case .offline = app.linkState { return true }; return false }
        XCTAssertTrue(offline)
        XCTAssertNil(app.connection)
        XCTAssertNil(app.sheetFlow, "connectivity problems don't open modal prompts")
        XCTAssertFalse(app.connections.profiles.isEmpty, "the saved NAS is kept")
    }

    func testRestartThenStoppingReconnectAttempts() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let nas = try XCTUnwrap(app.environment.fixtureNAS)
        try await app.restartNAS()
        XCTAssertEqual(app.linkState, .restarting(attempt: 0))
        XCTAssertNil(app.connection, "stale sessions are dropped")
        app.stopReconnectAttempts()
        if case .offline = app.linkState {} else { XCTFail("expected offline after stopping, got \(app.linkState)") }
        let requests = await nas.powerRequests
        XCTAssertEqual(requests, ["reboot"], "restart sent exactly once")
    }

    func testShutdownTransitionsToPoweredOff() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.linkState == .connected }
        try await app.shutDownNAS()
        XCTAssertEqual(app.linkState, .shuttingDown)
        let off = await waitFor(12) { app.linkState == .poweredOff }
        XCTAssertTrue(off, "connection loss after shutdown is expected and reported as powered off")
        let requests = await app.environment.fixtureNAS?.powerRequests
        XCTAssertEqual(requests, ["shutdown"])
    }

    func testDownloadPollingStopsWhenCancelled() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.linkState == .connected }
        app.section = .downloads
        let downloads = try XCTUnwrap(app.downloads)
        downloads.start()
        let loaded = await waitFor { downloads.hasLoaded }
        XCTAssertTrue(loaded)
        XCTAssertEqual(downloads.pollInterval, .milliseconds(500), "fast polling while visible with active tasks")
        app.section = .files
        XCTAssertEqual(downloads.pollInterval, .seconds(15), "slower when not visible")
        app.isAppActive = false
        XCTAssertEqual(downloads.pollInterval, .seconds(30), "suspended to a slow heartbeat while inactive")
        downloads.stop()
        let nas = try XCTUnwrap(app.environment.fixtureNAS)
        let before = await nas.requestLog.filter { $0 == "SYNO.DownloadStation.Task.list" }.count
        try await Task.sleep(for: .milliseconds(1_500))
        let after = await nas.requestLog.filter { $0 == "SYNO.DownloadStation.Task.list" }.count
        XCTAssertEqual(before, after, "no polling after stop")
    }

    func testSwitchingNASCancelsFileStoreWork() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let second = try XCTUnwrap(app.connections.profiles.first { $0.displayName == "Offsite Backup" })
        let previousFiles = app.files
        app.switchTo(profileID: second.id)
        XCTAssertNil(app.files, "stores for the previous NAS are torn down")
        XCTAssertNotNil(previousFiles)
        let connected = await waitFor { app.linkState == .connected && app.activeProfileID == second.id }
        XCTAssertTrue(connected)
        XCTAssertEqual(app.connection?.route.candidate.route, .relay, "relay-only QuickConnect fixture reports the relay route")
    }

    func testFileBrowserFoldersFirstPagingAndSelectionPreservation() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let files = try XCTUnwrap(app.files)
        files.navigate(to: "/Projects")
        _ = await waitFor { files.hasLoadedOnce && !files.isLoading }
        let firstFile = try XCTUnwrap(files.items.firstIndex { !$0.isDirectory })
        XCTAssertTrue(files.items[..<firstFile].allSatisfy(\.isDirectory), "folders first")
        XCTAssertTrue(files.items[firstFile...].allSatisfy { !$0.isDirectory })
        files.selection = ["/Projects/NAS Guy"]
        files.refresh()
        _ = await waitFor { !files.isLoading }
        XCTAssertEqual(files.selection, ["/Projects/NAS Guy"], "selection preserved after a safe refresh")

        files.navigate(to: "/Projects/Generated Reports")
        _ = await waitFor { files.hasLoadedOnce && !files.isLoading }
        XCTAssertEqual(files.items.count, 500)
        XCTAssertTrue(files.paging.hasMore)
        files.loadMore()
        _ = await waitFor { files.items.count == 1_000 }
        XCTAssertEqual(files.items.count, 1_000)
        files.goBack()
        _ = await waitFor { files.currentPath == "/Projects" && !files.isLoading }
        XCTAssertTrue(files.canGoForward)
    }

    func testDroppingItemsOnAFolderMovesOrCopiesThem() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let files = try XCTUnwrap(app.files)
        files.navigate(to: "/Projects")
        _ = await waitFor { files.hasLoadedOnce && !files.isLoading }

        // Where it already is, or a folder into itself: nothing happens.
        files.dropItems(paths: ["/Projects/NAS Guy"], into: "/Projects", copy: false)
        files.dropItems(paths: ["/Projects/NAS Guy"], into: "/Projects/NAS Guy", copy: false)
        XCTAssertTrue(files.operations.isEmpty)

        files.dropItems(paths: ["/Projects/🚀 Launch Plan.key"], into: "/Projects/Empty Folder", copy: false)
        _ = await waitFor { files.operations.count == 1 && files.operations.allSatisfy { $0.state != .running } }
        files.dropItems(paths: ["/Projects/Website Redesign"], into: "/Projects/Empty Folder", copy: true)
        _ = await waitFor { files.operations.count == 2 && files.operations.allSatisfy { $0.state != .running } }

        files.navigate(to: "/Projects/Empty Folder")
        _ = await waitFor { files.currentPath == "/Projects/Empty Folder" && files.hasLoadedOnce && !files.isLoading }
        XCTAssertEqual(Set(files.items.map(\.name)), ["🚀 Launch Plan.key", "Website Redesign"])
        files.navigate(to: "/Projects")
        _ = await waitFor { files.currentPath == "/Projects" && !files.isLoading }
        XCTAssertFalse(files.items.contains { $0.name == "🚀 Launch Plan.key" }, "moved, not copied")
        XCTAssertTrue(files.items.contains { $0.name == "Website Redesign" }, "copied with Option")
    }

    func testTorrentFilesCanBeChosenFromTheKeyboard() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.downloads?.hasLoaded == true }
        let store = TorrentDetailStore(taskID: "dbid_108", app: app)
        await store.loadFiles()
        XCTAssertEqual(store.files.count, 266)

        XCTAssertEqual(store.moveFileSelection(down: true, extending: false), 0, "the first press lands on the first file")
        XCTAssertEqual(store.moveFileSelection(down: true, extending: true), 1)
        XCTAssertEqual(store.fileSelection, [0, 1])
        XCTAssertTrue(store.toggleSelectedFiles())
        XCTAssertFalse(store.files[0].wanted)
        XCTAssertFalse(store.files[1].wanted)

        store.fileSelection = []
        store.collapsedFolders = ["Season 1"]
        let first = try XCTUnwrap(store.moveFileSelection(down: true, extending: false))
        XCTAssertNotEqual(store.files.first { $0.index == first }?.folder, "Season 1", "files in a closed folder are skipped")
        store.fileSelection = []
        XCTAssertFalse(store.toggleSelectedFiles())
    }

    func testTabsKeepTheirOwnFolderHistoryAndSelection() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let files = try XCTUnwrap(app.files)
        files.navigate(to: "/Projects")
        _ = await waitFor { files.hasLoadedOnce && !files.isLoading }
        files.selection = ["/Projects/NAS Guy"]
        XCTAssertFalse(files.showsTabs)

        files.openTab("/Documents")
        _ = await waitFor { files.currentPath == "/Documents" && !files.isLoading }
        XCTAssertTrue(files.showsTabs)
        XCTAssertEqual(files.tabs.map(\.title), ["Projects", "Documents"])
        XCTAssertFalse(files.canGoBack, "a new tab starts its own history")

        let first = try XCTUnwrap(files.tabs.first?.id)
        files.selectTab(first)
        _ = await waitFor { files.currentPath == "/Projects" }
        XCTAssertEqual(files.selection, ["/Projects/NAS Guy"], "the tab kept its selection")
        XCTAssertTrue(files.canGoBack, "and its history")

        files.cycleTab(forward: true)
        XCTAssertEqual(files.currentPath, "/Documents")
        files.closeTab(try XCTUnwrap(files.activeTabID))
        XCTAssertEqual(files.currentPath, "/Projects")
        XCTAssertFalse(files.showsTabs, "the bar hides with one tab left")
    }

    func testConnectionChecksSeedFilesAndSystemWithoutAskingAgain() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let files = try XCTUnwrap(app.files)
        let system = try XCTUnwrap(app.system)
        XCTAssertTrue(files.hasLoadedOnce, "shared folders read while connecting are shown at once")
        XCTAssertFalse(files.items.isEmpty)
        XCTAssertNotNil(system.snapshot, "System opens with the snapshot read while connecting")
        let nas = try XCTUnwrap(app.environment.fixtureNAS)
        let shareListings = await nas.requestLog.filter { $0 == "SYNO.FileStation.List.list_share" }.count
        XCTAssertEqual(shareListings, 1, "the root listing isn't fetched twice")
    }

    func testRevisitedFolderAppearsImmediatelyThenRefreshes() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let files = try XCTUnwrap(app.files)
        files.navigate(to: "/Projects")
        _ = await waitFor { files.hasLoadedOnce && !files.isLoading }
        let projects = files.items
        files.navigate(to: "/Projects/NAS Guy")
        _ = await waitFor { files.hasLoadedOnce && !files.isLoading }
        files.goBack()
        XCTAssertEqual(files.currentPath, "/Projects")
        XCTAssertEqual(files.items, projects, "cached contents shown without waiting")
        XCTAssertTrue(files.isLoading, "…while a fresh copy is fetched")
        let refreshed = await waitFor { !files.isLoading }
        XCTAssertTrue(refreshed)
        XCTAssertEqual(files.items, projects)
    }

    func testSelectingAFolderStartsLoadingIt() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let files = try XCTUnwrap(app.files)
        files.navigate(to: "/Projects")
        _ = await waitFor { files.hasLoadedOnce && !files.isLoading }
        let nas = try XCTUnwrap(app.environment.fixtureNAS)
        let before = await nas.requestLog.filter { $0 == "SYNO.FileStation.List.list" }.count
        files.selection = ["/Projects/NAS Guy"]
        let prefetched = await waitUntil(timeout: 5) {
            await nas.requestLog.filter { $0 == "SYNO.FileStation.List.list" }.count >= before + 2
        }
        XCTAssertTrue(prefetched, "folders and files of the selected folder requested")
        try await Task.sleep(for: .milliseconds(300))
        files.navigate(to: "/Projects/NAS Guy")
        XCTAssertTrue(files.hasLoadedOnce, "opening a prefetched folder shows its contents at once")
        XCTAssertFalse(files.items.isEmpty)
    }

    func testDiagnosticsReportIsRedacted() async throws {
        let app = makeApp(.standard, onboarding: false)
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let report = await app.diagnosticsReport()
        XCTAssertFalse(report.contains("studio-nas.local"))
        XCTAssertFalse(report.contains("admin"))
        XCTAssertFalse(report.contains("relay-only"))
        XCTAssertFalse(report.contains(FixtureNAS.password))
        XCTAssertFalse(report.contains("fixture-sid"))
        XCTAssertTrue(report.contains("Files: Available"))
    }
}
