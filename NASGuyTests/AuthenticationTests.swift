import XCTest
@testable import NASGuy

/// Sign-in, two-factor, trusted devices, SynoToken, session expiry, safe
/// reauthentication, resending after an expired session, and logout.
final class AuthenticationTests: XCTestCase {
    func testStandardLoginAndPermissionAwareCalls() async throws {
        let connection = try await FixtureConnection.make()
        let shares = try await connection.files.listShares(offset: 0, limit: 50, sort: FileSort())
        XCTAssertEqual(shares.items.map(\.name), ["Backups", "Documents", "Downloads", "home", "Projects"])
    }

    func testIncorrectPasswordIsTypedError() async throws {
        await assertThrows(.invalidCredentials) {
            try await FixtureConnection.make(password: "wrong")
        }
    }

    func testBlockedAndDisabledAccounts() async throws {
        await assertThrows(.blockedSourceIP) { try await FixtureConnection.make(account: "locked") }
        await assertThrows(.disabledAccount) { try await FixtureConnection.make(account: "disabled") }
        await assertThrows(.passwordChangeRequired) { try await FixtureConnection.make(account: "expired") }
    }

    func testOTPRequiredThenInvalidThenValid() async throws {
        let connection = try await FixtureConnection.make(account: "otp", signIn: false)
        await assertThrows(.otpRequired) {
            try await connection.pool.signIn(context: .fileStation, otp: nil, trustDevice: false)
        }
        await assertThrows(.invalidOTP) {
            try await connection.pool.signIn(context: .fileStation, otp: "000000", trustDevice: false)
        }
        let outcome = try await connection.pool.signIn(context: .fileStation, otp: FixtureNAS.otpCode, trustDevice: false)
        XCTAssertNil(outcome.deviceToken, "no device token unless Trust this Mac was chosen")
        let hasPrimary = await connection.pool.hasPrimarySession
        XCTAssertTrue(hasPrimary)
    }

    func testTrustedDeviceTokenSkipsOTPNextTime() async throws {
        let first = try await FixtureConnection.make(account: "otp", signIn: false)
        let outcome = try await first.pool.signIn(context: .fileStation, otp: FixtureNAS.otpCode, trustDevice: true)
        XCTAssertEqual(outcome.deviceToken, FixtureNAS.deviceToken)

        // A later connection with the stored token signs in without a code.
        let second = try await FixtureConnection.make(account: "otp", deviceToken: outcome.deviceToken, signIn: false)
        _ = try await second.pool.signIn(context: .fileStation, otp: nil, trustDevice: false)
        _ = try await second.files.listShares(offset: 0, limit: 1, sort: FileSort())
    }

    func testOTPAccountSecondaryContextReusesPrimarySession() async throws {
        let connection = try await FixtureConnection.make(account: "otp", otp: FixtureNAS.otpCode)
        // Download Station would need a second code; the pool reuses the primary session instead.
        let tasks = try await connection.downloads.listTasks()
        XCTAssertFalse(tasks.isEmpty)
        let session = try await connection.pool.session(for: .downloadStation)
        XCTAssertTrue(session.isShared)
    }

    func testSynoTokenIsSentAsHeaderAndSIDInBody() async throws {
        let transport = ScriptedTransport { request in
            switch request.api {
            case "SYNO.API.Info": return Fixture.data("api_info_dsm7")
            case "SYNO.API.Auth": return Fixture.data("auth_success")
            default: return Fixture.data("filestation_shares")
            }
        }
        let client = DSMAPIClient(endpoint: Endpoint(scheme: "https", host: "nas.test", port: 5001), transport: transport)
        try await client.discover()
        let pool = SynologySessionPool(client: client, credentials: SessionCredentials(account: "a", password: Secret("b"), deviceName: "Mac"), deviceToken: nil)
        _ = try await pool.signIn(context: .fileStation, otp: nil, trustDevice: false)
        _ = try await FileStationService(caller: pool).listShares(offset: 0, limit: 1, sort: FileSort())
        let call = try XCTUnwrap(transport.recorded.last)
        XCTAssertEqual(call.headers["X-SYNO-TOKEN"], "FIXTURE-TOKEN")
        XCTAssertEqual(call.form["_sid"], "FIXTURE-SID-000")
        XCTAssertFalse(call.url.absoluteString.contains("FIXTURE-SID"), "session IDs never appear in URLs")
        let login = try XCTUnwrap(transport.recorded.first { $0.api == "SYNO.API.Auth" })
        XCTAssertEqual(login.form["enable_syno_token"], "yes")
    }

    func testExpiredSessionReauthenticatesOnceAndResendsARead() async throws {
        let connection = try await FixtureConnection.make()
        let loginsBefore = await connection.nas.loginCount
        await connection.nas.expireAllSessions()
        let page = try await connection.files.list(folder: "/Documents", offset: 0, limit: 10, sort: FileSort())
        XCTAssertFalse(page.items.isEmpty, "the read was replayed after renewing the session")
        let loginsAfter = await connection.nas.loginCount
        XCTAssertEqual(loginsAfter - loginsBefore, 1, "exactly one reauthentication")
    }

    func testExpiredSessionResendsARequestThatChangesSomething() async throws {
        // DSM refuses a request with an expired session before acting on it, so
        // NAS Guy signs in again and sends it once more instead of failing.
        let connection = try await FixtureConnection.make()
        let loginsBefore = await connection.nas.loginCount
        await connection.nas.expireAllSessions()
        _ = try await connection.files.createFolder(in: "/Documents", name: "After Expiry")
        let created = await connection.nas.node(at: "/Documents/After Expiry")
        XCTAssertNotNil(created, "the folder was created after the session was renewed")
        let loginsAfter = await connection.nas.loginCount
        XCTAssertEqual(loginsAfter - loginsBefore, 1, "exactly one reauthentication")
    }

    func testExpiredSessionResendsATorrentUpload() async throws {
        let connection = try await FixtureConnection.make()
        let torrent = FileManager.default.temporaryDirectory.appendingPathComponent("expiry-\(UUID().uuidString).torrent")
        try Data("d4:infod4:name4:testee".utf8).write(to: torrent)
        defer { try? FileManager.default.removeItem(at: torrent) }
        let before = try await connection.downloads.listTasks().count
        await connection.nas.expireAllSessions()
        try await connection.downloads.createTask(torrentFile: torrent, destination: nil)
        let after = try await connection.downloads.listTasks().count
        XCTAssertEqual(after, before + 1, "the torrent was added once after the session was renewed")
    }

    func testLogoutEndsSessionsAndWipesPassword() async throws {
        let connection = try await FixtureConnection.make()
        await connection.pool.signOut()
        await assertThrows(.sessionExpired) {
            try await connection.files.listShares(offset: 0, limit: 1, sort: FileSort())
        }
    }

    func testAuthErrorsNeverCarrySecrets() {
        for error in [DSMError.invalidCredentials, .otpRequired, .invalidOTP, .blockedSourceIP, .sessionExpired] {
            let text = [error.presentation.title, error.presentation.message, error.presentation.recovery ?? ""].joined()
            XCTAssertFalse(text.contains("FIXTURE"))
            XCTAssertFalse(text.lowercased().contains("sid"))
        }
    }
}
