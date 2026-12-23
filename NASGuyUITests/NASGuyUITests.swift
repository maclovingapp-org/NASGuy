import XCTest

/// UI tests against deterministic fixture data (no NAS hardware needed).
/// Each test launches the app with `-NASGuyFixtureMode`, which exists only in
/// Debug builds.
final class NASGuyUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ mode: String = "standard", _ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-NASGuyFixtureMode", mode] + extra
        app.launch()
        app.activate()
        return app
    }

    private func attachScreenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func fillOnboarding(_ app: XCUIApplication, address: String, username: String, password: String) {
        let addressField = app.textFields["address-field"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 10))
        addressField.click()
        addressField.typeText(address)
        let usernameField = app.textFields["username-field"]
        usernameField.click()
        usernameField.typeText(username)
        let passwordField = app.secureTextFields["password-field"]
        passwordField.click()
        passwordField.typeText(password)
    }

    // MARK: Onboarding & connection

    func testFirstRunOnboardingDirectConnection() {
        let app = launch("standard", ["-NASGuyFixtureOnboarding", "YES"])
        XCTAssertTrue(element(app, "onboarding").waitForExistence(timeout: 10))
        attachScreenshot(app, "Onboarding")
        fillOnboarding(app, address: "studio-nas.local", username: "admin", password: "nasguy")
        app.buttons["connect-button"].click()
        XCTAssertTrue(element(app, "capability-summary").waitForExistence(timeout: 15))
        attachScreenshot(app, "Capability summary")
        app.buttons["finish-connection"].click()
        XCTAssertTrue(element(app, "file-table").waitForExistence(timeout: 10))
    }

    func testDirectConnectionFormValidation() {
        let app = launch("standard", ["-NASGuyFixtureOnboarding", "YES"])
        XCTAssertTrue(app.buttons["connect-button"].waitForExistence(timeout: 10))
        app.buttons["connect-button"].click()
        XCTAssertTrue(app.staticTexts["Error: Enter the address of your NAS."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Error: Enter your DSM username."].exists)
    }

    func testTwoFactorFlow() {
        let app = launch("standard", ["-NASGuyFixtureOnboarding", "YES"])
        fillOnboarding(app, address: "studio-nas.local", username: "otp", password: "nasguy")
        app.buttons["connect-button"].click()
        let code = app.textFields["otp-field"]
        XCTAssertTrue(code.waitForExistence(timeout: 15))
        attachScreenshot(app, "Verification code")
        code.typeText("000000\r")
        XCTAssertTrue(element(app, "otp-error").waitForExistence(timeout: 10))
        code.typeText("123456\r")
        XCTAssertTrue(element(app, "capability-summary").waitForExistence(timeout: 15))
    }

    func testCertificateTrustFlow() {
        let app = launch("standard", ["-NASGuyFixtureOnboarding", "YES"])
        fillOnboarding(app, address: "selfsigned.nas.test", username: "admin", password: "nasguy")
        app.buttons["connect-button"].click()
        XCTAssertTrue(element(app, "certificate-details").waitForExistence(timeout: 15))
        let fingerprint = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'SHA-256 fingerprint'")).firstMatch
        XCTAssertTrue(fingerprint.exists, "fingerprint is shown")
        XCTAssertTrue(fingerprint.label.contains("3F:A2:91:0C"), "the fingerprint is read out: \(fingerprint.label)")
        attachScreenshot(app, "Certificate decision")
        app.buttons["trust-certificate"].click()
        XCTAssertTrue(element(app, "capability-summary").waitForExistence(timeout: 15))
    }

    // MARK: Files

    func testFileBrowsingSelectionAndInspector() {
        let app = launch()
        let table = element(app, "file-table")
        XCTAssertTrue(table.waitForExistence(timeout: 15))
        let documents = table.descendants(matching: .any)["Documents"]
        XCTAssertTrue(documents.waitForExistence(timeout: 10))
        documents.doubleClick()
        let budget = table.descendants(matching: .any)["Budget 2026.xlsx"]
        XCTAssertTrue(budget.waitForExistence(timeout: 10))
        budget.click()
        XCTAssertTrue(element(app, "file-inspector").staticTexts["Office Open XML spreadsheet"].waitForExistence(timeout: 5))
        XCTAssertTrue(table.descendants(matching: .any)["Café ☕️ notes.txt"].exists, "Unicode and emoji names render")
        attachScreenshot(app, "Files")
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(table.descendants(matching: .any)["Projects"].waitForExistence(timeout: 10), "Back returns to shared folders")
    }

    func testDeleteConfirmationIdentifiesNAS() {
        let app = launch("standard", ["-NASGuyPath", "/Documents", "-NASGuySelect", "/Documents/Budget 2026.xlsx", "-NASGuyShowSheet", "delete"])
        let confirm = app.buttons["confirm-delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Studio NAS' OR value CONTAINS 'Studio NAS'")).firstMatch.exists)
        attachScreenshot(app, "Delete confirmation")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(confirm.waitForExistence(timeout: 2))
    }

    func testSearch() {
        let app = launch("standard", ["-files.viewMode", "list"])
        XCTAssertTrue(element(app, "file-table").waitForExistence(timeout: 15))
        app.typeKey("f", modifierFlags: .command)
        let search = app.textFields["search-field"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.typeText("budget")
        XCTAssertTrue(element(app, "file-table").descendants(matching: .any)["Budget 2026.xlsx"].waitForExistence(timeout: 10))
        attachScreenshot(app, "Search results")
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "zzzznothing")
        XCTAssertTrue(element(app, "no-search-results").waitForExistence(timeout: 10))
    }

    func testNewFolderIsNamedInPlace() {
        let app = launch("standard", ["-NASGuyPath", "/Projects"])
        XCTAssertTrue(element(app, "file-table").descendants(matching: .any)["NAS Guy"].waitForExistence(timeout: 15))
        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(element(app, "file-table").descendants(matching: .any)["untitled folder"].waitForExistence(timeout: 5))
        app.typeText("UI Test Folder\r")
        XCTAssertTrue(element(app, "file-table").descendants(matching: .any)["UI Test Folder"].waitForExistence(timeout: 10))
    }

    func testUploadPanelOpensForCurrentFolder() {
        let app = launch("standard", ["-NASGuyPath", "/Projects"])
        XCTAssertTrue(element(app, "file-table").descendants(matching: .any)["NAS Guy"].waitForExistence(timeout: 15))
        app.typeKey("u", modifierFlags: [.command, .shift])
        let panel = app.sheets.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "the native open panel appears as a sheet")
        attachScreenshot(app, "Upload panel")
        app.typeKey(.escape, modifierFlags: [])
    }

    // MARK: Downloads

    func testAddDownloadSheetValidatesAndAdds() {
        let app = launch("standard", ["-NASGuySection", "downloads"])
        XCTAssertTrue(element(app, "download-table").waitForExistence(timeout: 15))
        app.typeKey("n", modifierFlags: .command)
        let links = element(app, "download-links")
        XCTAssertTrue(links.waitForExistence(timeout: 5))
        links.click()
        links.typeText("not a link")
        XCTAssertFalse(app.buttons["submit-download"].isEnabled, "invalid input can't be submitted")
        links.typeKey("a", modifierFlags: .command)
        links.typeText("https://example.test/fixture-image.iso\nmagnet:?xt=urn:btih:abcdef")
        attachScreenshot(app, "Add Download")
        XCTAssertTrue(app.buttons["submit-download"].isEnabled)
        app.buttons["submit-download"].click()
        XCTAssertTrue(element(app, "download-table").descendants(matching: .any)["fixture-image.iso"].waitForExistence(timeout: 10))
    }

    func testPauseAndResume() {
        let app = launch("standard", ["-NASGuySection", "downloads"])
        let table = element(app, "download-table")
        let ubuntu = table.descendants(matching: .any)["ubuntu-24.04.1-desktop-amd64.iso"]
        XCTAssertTrue(ubuntu.waitForExistence(timeout: 15))
        ubuntu.click()
        app.buttons["toolbar-pause"].click()
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH 'Paused'"), object: ubuntu)
        XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 10), .completed, "the row reads Paused")
        app.buttons["toolbar-resume"].click()
        let downloading = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH 'Downloading'"), object: ubuntu)
        XCTAssertEqual(XCTWaiter.wait(for: [downloading], timeout: 10), .completed, "the row reads Downloading")
    }

    func testNoDownloadStationPackage() {
        let app = launch("limitedPermissions", ["-NASGuySection", "downloads"])
        XCTAssertTrue(element(app, "downloads-unavailable").waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Download Station isn’t installed"].exists)
    }

    // MARK: System

    func testSystemDashboard() {
        let app = launch("warnings", ["-NASGuySection", "system"])
        let headline = element(app, "health-headline")
        XCTAssertTrue(headline.waitForExistence(timeout: 15))
        XCTAssertTrue(headline.label.hasPrefix("This NAS needs a little attention."), headline.label)
        attachScreenshot(app, "System (warnings)")
    }

    func testRestartConfirmation() {
        let app = launch("standard", ["-NASGuySection", "system", "-NASGuyShowSheet", "restart"])
        let confirm = app.buttons["confirm-restart"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Restart Studio NAS?"].exists)
        attachScreenshot(app, "Restart confirmation")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(confirm.waitForExistence(timeout: 2), "Escape cancels without restarting")
    }

    func testShutdownRequiresTypedName() {
        let app = launch("standard", ["-NASGuySection", "system", "-NASGuyShowSheet", "shutdown"])
        let confirm = app.buttons["confirm-shutdown"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15))
        XCTAssertFalse(confirm.isEnabled)
        let field = app.textFields["shutdown-confirm-field"]
        field.typeText("Studio")
        XCTAssertFalse(confirm.isEnabled)
        field.typeText(" NAS")
        XCTAssertTrue(confirm.isEnabled)
        attachScreenshot(app, "Shutdown confirmation")
        app.typeKey(.escape, modifierFlags: [])
    }

    // MARK: App

    func testSettingsWindow() {
        let app = launch()
        XCTAssertTrue(element(app, "file-table").waitForExistence(timeout: 15))
        app.typeKey(",", modifierFlags: .command)
        let settings = app.windows.containing(.any, identifier: "settings").firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Connections"].exists || app.radioButtons["Connections"].exists || app.toolbars.buttons["Connections"].exists)
    }

    func testOfflineRecovery() {
        let app = launch("offline")
        let reconnect = app.buttons["offline-reconnect"]
        XCTAssertTrue(reconnect.waitForExistence(timeout: 15))
        attachScreenshot(app, "Offline")
        reconnect.click()
        XCTAssertTrue(reconnect.waitForExistence(timeout: 15), "stays usable after another failed attempt")
    }

    func testKeyboardShortcutsSwitchSections() {
        let app = launch()
        XCTAssertTrue(element(app, "file-table").waitForExistence(timeout: 15))
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(element(app, "downloads-view").waitForExistence(timeout: 10))
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(element(app, "system-view").waitForExistence(timeout: 10))
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(element(app, "files-view").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "file-inspector").waitForExistence(timeout: 5), "the details panel is always shown")
    }

    func testLightAppearance() {
        let app = launch("standard", ["-NASGuyAppearance", "light"])
        XCTAssertTrue(element(app, "file-table").waitForExistence(timeout: 15))
        attachScreenshot(app, "Light appearance")
    }

    func testDarkAppearance() {
        let app = launch("standard", ["-NASGuyAppearance", "dark", "-NASGuySection", "system"])
        XCTAssertTrue(element(app, "health-headline").waitForExistence(timeout: 15))
        attachScreenshot(app, "Dark appearance")
    }
}
