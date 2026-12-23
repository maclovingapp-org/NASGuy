import XCTest
@testable import NASGuy

/// Tolerant wire decoding, API discovery, version negotiation, envelope
/// handling, error mapping, and request encoding.
final class WireProtocolTests: XCTestCase {
    // MARK: Tolerant values

    func testLenientNumbersBooleansAndDates() throws {
        let value = try JSONValue.parse(Data(#"{"a":"42","b":42.0,"c":"yes","d":0,"e":"NULL","f":"1780000000","g":1780000000000,"h":"2026-09-01 10:00:00","i":null,"j":"12.5%"}"#.utf8))
        XCTAssertEqual(value["a"]?.int, 42)
        XCTAssertEqual(value["b"]?.int64, 42)
        XCTAssertEqual(value["c"]?.bool, true)
        XCTAssertEqual(value["d"]?.bool, false)
        XCTAssertNil(value["e"]?.nonEmptyString, "DSM's \"NULL\" placeholder is treated as missing")
        XCTAssertEqual(value["f"]?.date, Date(timeIntervalSince1970: 1_780_000_000))
        XCTAssertEqual(value["g"]?.date, Date(timeIntervalSince1970: 1_780_000_000), "millisecond timestamps are recognized")
        XCTAssertNotNil(value["h"]?.date)
        XCTAssertNil(value["i"]?.string)
        XCTAssertEqual(value["j"]?.double, 12.5)
        XCTAssertNil(value["missing"])
    }

    func testMalformedDataIsTypedError() {
        XCTAssertThrowsError(try JSONValue.parse(Fixture.data("error_malformed.html"))) { error in
            guard case .malformedResponse = error.asDSMError else { return XCTFail("\(error)") }
        }
    }

    func testJSONTextEscapesSpecialCharacters() {
        let value: JSONValue = ["path": "/Projects/Q3 “draft” \"plan\"\n", "n": 3, "list": ["a,b", "c"]]
        let reparsed = try? JSONValue.parse(Data(value.jsonText.utf8))
        XCTAssertEqual(reparsed, value)
    }

    // MARK: API discovery & negotiation

    func testCatalogFromRealDSM7Discovery() {
        let catalog = APICatalog.parse(Fixture.payload("api_info_dsm7"))
        XCTAssertGreaterThan(catalog.count, 30)
        let list = catalog.descriptor(for: "SYNO.FileStation.List")
        XCTAssertEqual(list?.path, "entry.cgi")
        XCTAssertEqual(list?.requestFormat, .json)
        XCTAssertEqual(catalog.descriptor(for: "SYNO.API.Auth")?.requestFormat, .plain)
        XCTAssertEqual(catalog.descriptor(for: "SYNO.DownloadStation.Task")?.path, "DownloadStation/task.cgi")
    }

    func testVersionNegotiationPicksHighestCommonVersion() throws {
        let catalog = APICatalog.parse(Fixture.payload("api_info_dsm7"))
        XCTAssertEqual(try catalog.negotiate("SYNO.API.Auth", supported: 3...7), 7)
        XCTAssertEqual(try catalog.negotiate("SYNO.FileStation.CopyMove", supported: 1...2), 2)
        XCTAssertEqual(try catalog.negotiate("SYNO.FileStation.Upload", supported: 2...2), 2)
        XCTAssertThrowsError(try catalog.negotiate("SYNO.FileStation.Upload", supported: 4...5)) { error in
            XCTAssertEqual(error as? DSMError, .unsupportedAPIVersion("File Station"))
        }
        XCTAssertThrowsError(try catalog.negotiate("SYNO.Surveillance.Camera", supported: 1...9)) { error in
            XCTAssertEqual(error as? DSMError, .apiUnavailable("this feature"))
        }
    }

    func testLegacyCatalogToleratesStringsAndBrokenEntries() throws {
        let catalog = APICatalog.parse(Fixture.payload("api_info_dsm6_legacy"))
        XCTAssertEqual(catalog.descriptor(for: "SYNO.API.Auth")?.path, "auth.cgi")
        XCTAssertEqual(try catalog.negotiate("SYNO.FileStation.List", supported: 1...2), 2, "string versions are accepted")
        XCTAssertNil(catalog.descriptor(for: "SYNO.Broken.Entry"), "entries missing a path are skipped, not fatal")
        XCTAssertEqual(catalog.descriptor(for: "SYNO.Unknown.Extra")?.requestFormat, .json, "unknown fields are ignored")
        XCTAssertEqual(try catalog.negotiate("SYNO.API.Auth", supported: 3...7), 6)
    }

    // MARK: Envelope

    func testHTTP200WithFailureEnvelopeIsNotSuccess() {
        XCTAssertThrowsError(try SynologyResponse.decode(Fixture.data("error_permission"), api: "SYNO.Core.System")) { error in
            XCTAssertEqual(error as? DSMError, .permissionDenied(feature: "system information"))
        }
        XCTAssertThrowsError(try SynologyResponse.decode(Data(#"{"data":{}}"#.utf8), api: "SYNO.API.Info")) { error in
            guard case .malformedResponse = error as? DSMError else { return XCTFail("\(error)") }
        }
    }

    func testAuthErrorCodesMapToTypedErrors() {
        let cases: [(Int, DSMError)] = [
            (400, .invalidCredentials), (401, .disabledAccount), (402, .permissionDenied(feature: nil)),
            (403, .otpRequired), (404, .invalidOTP), (406, .otpEnforced), (407, .blockedSourceIP),
            (409, .passwordExpired), (410, .passwordChangeRequired),
        ]
        for (code, expected) in cases {
            XCTAssertEqual(DSMErrorCodes.map(code: code, api: "SYNO.API.Auth"), expected, "code \(code)")
        }
    }

    func testCommonAndPackageCodes() {
        XCTAssertEqual(DSMErrorCodes.map(code: 119, api: "SYNO.FileStation.List"), .sessionExpired)
        XCTAssertEqual(DSMErrorCodes.map(code: 106, api: "SYNO.DownloadStation.Task"), .sessionExpired)
        XCTAssertEqual(DSMErrorCodes.map(code: 102, api: "SYNO.DownloadStation.Task"), .apiUnavailable("Download Station"))
        XCTAssertEqual(DSMErrorCodes.map(code: 105, api: "SYNO.Storage.CGI.Storage"), .permissionDenied(feature: "storage information"))
        XCTAssertEqual(DSMErrorCodes.map(code: 416, api: "SYNO.FileStation.Upload"), .insufficientNASStorage)
        XCTAssertEqual(DSMErrorCodes.map(code: 408, api: "SYNO.FileStation.List"), .fileNotFound)
        XCTAssertEqual(DSMErrorCodes.map(code: 402, api: "SYNO.DownloadStation.Task"), .permissionDenied(feature: "the destination folder"))
        // The same code means different things in different API families.
        XCTAssertEqual(DSMErrorCodes.map(code: 400, api: "SYNO.API.Auth"), .invalidCredentials)
        XCTAssertEqual(DSMErrorCodes.map(code: 400, api: "SYNO.FileStation.List"), .server(code: 400, api: "SYNO.FileStation.List"))
    }

    func testNestedFileStationConflictIsUnwrapped() {
        XCTAssertThrowsError(try SynologyResponse.decode(Fixture.data("copymove_conflict"), api: "SYNO.FileStation.CopyMove")) { error in
            XCTAssertEqual(error as? DSMError, .fileConflict(name: "report.pdf"))
        }
    }

    // MARK: Request encoding

    func testJSONFormatQuotesStringsSoNumericNamesSurvive() {
        XCTAssertEqual(RequestEncoder.encode(.string("123"), format: .json), "\"123\"")
        XCTAssertEqual(RequestEncoder.encode(.string("123"), format: .plain), "123")
        XCTAssertEqual(RequestEncoder.encode(.bool(true), format: .json), "true")
        XCTAssertEqual(RequestEncoder.encode(.list(["/a", "/b \"c\""]), format: .plain), #"["/a","/b \"c\""]"#)
        XCTAssertEqual(RequestEncoder.encode(.commaList(["a,b", #"c\d"#]), format: .plain), #"a\,b,c\\d"#)
    }

    func testFormBodyPercentEncodesUnicodeAndReservedCharacters() {
        var request = SynologyRequest(api: "SYNO.FileStation.List", method: "list", version: 2, context: .fileStation)
        request.add("folder_path", .string("/Projects/日本語 & “Q3”+=?"))
        let body = String(decoding: RequestEncoder.formBody(for: request, format: .json, sid: "SID"), as: UTF8.self)
        XCTAssertFalse(body.contains(" "))
        XCTAssertFalse(body.contains("&folder_path=/"))
        let decoded = FixtureTransport.parseForm(Data(body.utf8))
        XCTAssertEqual(decoded["folder_path"], "\"/Projects/日本語 & “Q3”+=?\"")
        XCTAssertEqual(decoded["_sid"], "SID")
        XCTAssertEqual(FixtureNAS.decodeString(decoded["folder_path"] ?? ""), "/Projects/日本語 & “Q3”+=?")
    }

    func testCredentialsTravelInPOSTBodyNeverInURL() async throws {
        let transport = ScriptedTransport { request in
            if request.api == "SYNO.API.Info" { return Fixture.data("api_info_dsm7") }
            return Fixture.data("auth_success")
        }
        let client = DSMAPIClient(endpoint: Endpoint(scheme: "https", host: "nas.test", port: 5001), transport: transport)
        try await client.discover()
        let auth = AuthenticationService(client: client)
        _ = try await auth.login(context: .fileStation, credentials: SessionCredentials(account: "alice", password: Secret("p@ss w0rd!"), deviceName: "Mac"),
                                 otp: "123456", deviceToken: nil, requestDeviceToken: false)
        let login = try XCTUnwrap(transport.recorded.last)
        XCTAssertNil(login.url.query(), "no query string at all")
        XCTAssertFalse(login.url.absoluteString.contains("alice"))
        XCTAssertEqual(login.form["account"], "alice")
        XCTAssertEqual(login.form["passwd"], "p@ss w0rd!")
        XCTAssertEqual(login.form["otp_code"], "123456")
        XCTAssertEqual(login.form["format"], "sid")
        XCTAssertEqual(login.url.lastPathComponent, "entry.cgi", "the negotiated path is used")
        XCTAssertNil(login.form["enable_device_token"], "trusted device only when explicitly requested")
    }
}
