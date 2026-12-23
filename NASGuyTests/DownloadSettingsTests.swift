import XCTest
@testable import NASGuy

/// Download Station's settings, moving tasks, and activity readings.
final class DownloadSettingsTests: XCTestCase {
    func testSettingsAreReadAndSaved() async throws {
        let service = try await FixtureConnection.make().downloads
        let old = try await service.serverSettings()
        var new = old
        new.torrentDownloadLimit = 5000
        new.torrentUploadLimit = 250
        new.usesSchedule = !(old.usesSchedule ?? false)
        try await service.save(new, replacing: old)
        let saved = try await service.serverSettings()
        XCTAssertEqual(saved, new)
        XCTAssertTrue(saved.hasLimits)
    }

    func testOnlyChangedSettingsAreSent() async throws {
        let caller = ScriptedCaller()
        let service = DownloadStationService(caller: caller)
        let old = DownloadServerSettings(torrentDownloadLimit: 100, torrentUploadLimit: 50, defaultDestination: "Downloads")
        try await service.save(old, replacing: old)
        var calls = await caller.calls
        XCTAssertTrue(calls.isEmpty, "nothing changed, nothing sent")
        var new = old
        new.torrentUploadLimit = 0
        try await service.save(new, replacing: old)
        calls = await caller.calls
        XCTAssertEqual(calls.map(\.method), ["setserverconfig"])
        let names = calls[0].parameters.map(\.name)
        XCTAssertTrue(names.contains("bt_max_upload"))
        XCTAssertFalse(names.contains("bt_max_download"))
        XCTAssertFalse(names.contains("default_destination"))
    }

    func testChangingATasksFolder() async throws {
        let service = try await FixtureConnection.make().downloads
        let result = try await service.setDestination("/Projects", ids: ["dbid_108"])
        XCTAssertEqual(result.succeededIDs, ["dbid_108"])
        XCTAssertTrue(result.failedIDs.isEmpty)
        let nowhere = try await service.setDestination("", ids: ["dbid_108"])
        XCTAssertEqual(nowhere.failedIDs, ["dbid_108"], "no folder, no change")
    }

    func testNetworkAndDiskActivity() throws {
        let json = #"{"network":[{"device":"eth0","rx":1,"tx":2},{"device":"total","rx":2048,"tx":1024}],"disk":{"total":{"read_byte":4096,"write_byte":512}}}"#
        let sample = SystemInformationService.sample(from: try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)), at: .now)
        XCTAssertEqual(sample.networkReceive, 2048)
        XCTAssertEqual(sample.networkSend, 1024)
        XCTAssertEqual(sample.diskRead, 4096)
        XCTAssertEqual(sample.diskWrite, 512)
        let empty = SystemInformationService.sample(from: .null, at: .now)
        XCTAssertNil(empty.networkReceive, "missing readings stay missing, not zero")
        XCTAssertNil(empty.diskRead)
    }
}
