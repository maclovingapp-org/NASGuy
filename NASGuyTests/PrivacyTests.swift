import XCTest
@testable import NASGuy

/// Secret handling and diagnostic redaction.
final class PrivacyTests: XCTestCase {
    func testSecretNeverPrintsAndWipes() {
        let secret = Secret("hunter2")
        XCTAssertEqual("\(secret)", "<secret>")
        XCTAssertEqual(String(reflecting: secret), "<secret>")
        XCTAssertEqual(secret.withValue { $0 }, "hunter2")
        secret.wipe()
        XCTAssertTrue(secret.isEmpty)
    }

    func testSessionDescriptionHidesSID() {
        let session = SynologySession(context: .fileStation, sid: "SUPERSECRETSID", synoToken: "TOKEN")
        XCTAssertFalse("\(session)".contains("SUPERSECRETSID"))
        XCTAssertFalse("\(session)".contains("TOKEN"))
    }

    func testRedactorRemovesSensitiveValuesAndPatterns() {
        var redactor = Redactor()
        redactor.register("alice", as: "user")
        redactor.register("my-quickconnect", as: "qc")
        redactor.register("SERIAL123456", as: "serial")
        let raw = """
        login account=alice passwd=hunter2 otp_code=123456 _sid=ABCDEFGHIJKLMNOPQRSTUVWXYZ012345 SynoToken=abc device_id=dev
        host nas.example.com ip 192.168.1.20 v6 fe80:0:0:0:1:2:3:4 qc my-quickconnect serial SERIAL123456
        share https://gofile.me/7Abc/XYZ path /Documents/Private/Tax Return.pdf mail someone@example.com
        """
        let redacted = redactor.redact(raw)
        for leaked in ["alice", "hunter2", "123456", "ABCDEFGHIJKLMNOPQRSTUVWXYZ012345", "nas.example.com", "192.168.1.20",
                       "fe80:0:0:0:1:2:3:4", "my-quickconnect", "SERIAL123456", "gofile.me", "/Documents/Private", "someone@example.com", "=abc", "=dev"] {
            XCTAssertFalse(redacted.contains(leaked), "leaked \(leaked): \(redacted)")
        }
        XCTAssertTrue(redacted.contains("<url>"))
        XCTAssertTrue(redacted.contains("<ip>"))
    }

    func testDiagnosticsReportRendersWithoutProfileDetails() {
        var redactor = Redactor()
        redactor.register("studio-nas.local", as: "host")
        let report = DiagnosticsReport(appVersion: "1.0 (1)", osVersion: "macOS", profiles: [
            .init(method: "direct", usesHTTP: false, hasPin: true, hasDeviceToken: false, remembersPassword: true),
        ], capabilityLines: ["Files: Available"], settingsLines: ["byteStyle=decimal"],
                                       events: [DiagnosticEvent(date: .now, category: "network", severity: .info, message: "Connected to studio-nas.local:5001")],
                                       redactor: redactor)
        let text = report.render()
        XCTAssertTrue(text.contains("method=direct"))
        XCTAssertTrue(text.contains("pinned=true"))
        XCTAssertFalse(text.contains("studio-nas.local"))
    }

    func testInMemoryVaultIsolationAndDeleteAll() throws {
        let vault = InMemoryVault()
        let a = UUID(), b = UUID()
        try vault.setString("pw", item: .password, profileID: a)
        try vault.setString("token", item: .deviceToken, profileID: a)
        try vault.setString("AA:BB", item: .certificatePin, profileID: a)
        try vault.setString("other", item: .password, profileID: b)
        vault.deleteAll(profileID: a)
        XCTAssertNil(vault.string(.password, profileID: a))
        XCTAssertNil(vault.string(.deviceToken, profileID: a))
        XCTAssertNil(vault.string(.certificatePin, profileID: a))
        XCTAssertEqual(vault.string(.password, profileID: b), "other")
        try vault.setString(nil, item: .password, profileID: b)
        XCTAssertEqual(vault.itemCount, 0)
    }

    /// Regression: locally signed builds could search the data-protection
    /// keychain but not add to it, so every saved password was silently
    /// lost. The real Keychain must round-trip a secret in this build.
    func testKeychainVaultActuallyPersistsSecrets() throws {
        let vault = KeychainVault(service: "com.macloving.nasguy.tests")
        let id = UUID()
        defer { vault.deleteAll(profileID: id) }
        try vault.setString("correct horse", item: .password, profileID: id)
        XCTAssertEqual(vault.string(.password, profileID: id), "correct horse")
        try vault.setString("battery staple", item: .password, profileID: id)
        XCTAssertEqual(vault.string(.password, profileID: id), "battery staple", "updates replace the saved value")
        try vault.delete(.password, profileID: id)
        XCTAssertNil(vault.string(.password, profileID: id))
    }

    func testProfileMetadataNeverContainsSecrets() throws {
        let directory = temporaryDirectory()
        let repository = ProfileRepository(directory: directory)
        let profile = NASProfile(displayName: "Home", method: .direct, address: "nas.local", username: "alice", rememberPassword: true)
        repository.save(.init(profiles: [profile], lastActiveProfileID: profile.id))
        let json = try String(contentsOf: directory.appending(path: "profiles.json"), encoding: .utf8)
        XCTAssertFalse(json.contains("\"password\""), "no password field is ever persisted")
        XCTAssertFalse(json.contains("sid"))
        let loaded = repository.load()
        XCTAssertEqual(loaded.profiles.map(\.id), [profile.id], "saved connections survive a relaunch")
        XCTAssertEqual(loaded.lastActiveProfileID, profile.id)
    }

    func testFixtureModeIsOnlyActivatedByLaunchArgument() {
        let environment = AppEnvironment.resolve(arguments: ["NASGuy"])
        // Running inside the unit-test host, the environment is inert but never a fixture scenario.
        XCTAssertNil(environment.fixtureMode)
    }
}
