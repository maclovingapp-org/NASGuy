import XCTest
@testable import NASGuy

/// Download Station task creation, decoding, actions, rates, ETA, and
/// availability handling.
final class DownloadStationTests: XCTestCase {
    func testCreateMagnetHTTPHTTPSAndFTPTasks() async throws {
        let connection = try await FixtureConnection.make()
        let before = await connection.nas.taskCount()
        let results = await connection.downloads.createTasks(links: [
            "magnet:?xt=urn:btih:0123456789abcdef&dn=Fixture",
            "http://example.test/a.iso",
            "https://example.test/b.iso?token=x,y",
            "ftp://files.example.test/c.tar.gz",
        ], destination: "/Downloads/ISOs/")
        XCTAssertTrue(results.allSatisfy { $0.error == nil })
        let after = await connection.nas.taskCount()
        XCTAssertEqual(after - before, 4, "one task per link; commas inside URLs aren't split")
        let tasks = try await connection.downloads.listTasks()
        let created = tasks.suffix(4)
        XCTAssertEqual(created.first?.sourceType, .bittorrent)
        XCTAssertTrue(created.allSatisfy { $0.destination == "Downloads/ISOs" }, "destination normalized without slashes")
    }

    func testCreateRequestSendsLinkAndDestination() async throws {
        let caller = ScriptedCaller()
        try await DownloadStationService(caller: caller).createTask(link: "https://example.test/x.iso", destination: "Downloads")
        let calls = await caller.calls
        let call = try XCTUnwrap(calls.last)
        XCTAssertEqual(call.method, "create")
        XCTAssertEqual(call.value(of: "uri"), .string("https://example.test/x.iso"))
        XCTAssertEqual(call.value(of: "destination"), .string("Downloads"))
    }

    func testTorrentFileSubmission() async throws {
        let connection = try await FixtureConnection.make()
        let torrent = temporaryDirectory().appending(path: "linux-distro.torrent")
        try Data("d8:announce35:udp://tracker.example.test:1337e".utf8).write(to: torrent)
        let before = await connection.nas.taskCount()
        try await connection.downloads.createTask(torrentFile: torrent, destination: "Downloads")
        let after = await connection.nas.taskCount()
        XCTAssertEqual(after, before + 1)
    }

    /// The DSM 7 catalog plus Download Station 2, as DSM 7.2+ advertises it.
    private func catalogWithDownloadStation2() -> APICatalog {
        guard case .object(var entries) = Fixture.payload("api_info_dsm7") else { fatalError("catalog") }
        entries["SYNO.DownloadStation2.Task"] = ["path": "entry.cgi", "minVersion": 1, "maxVersion": 2, "requestFormat": "JSON"]
        return APICatalog.parse(.object(entries))
    }

    private func smallTorrent() throws -> URL {
        let url = temporaryDirectory().appending(path: "show.torrent")
        try Data("d8:announce35:udp://tracker.example.test:1337e".utf8).write(to: url)
        return url
    }

    func testTorrentUsesDownloadStation2OnDSM7() async throws {
        let caller = ScriptedCaller(catalog: catalogWithDownloadStation2())
        try await DownloadStationService(caller: caller).createTask(torrentFile: try smallTorrent(), destination: "/Downloads/Torrent")
        let calls = await caller.calls
        XCTAssertEqual(calls.count, 1)
        let call = try XCTUnwrap(calls.last)
        XCTAssertEqual(call.api, "SYNO.DownloadStation2.Task")
        XCTAssertEqual(call.method, "create")
        XCTAssertEqual(call.version, 2)
        XCTAssertEqual(call.value(of: "type"), .rawJSON("\"file\""))
        XCTAssertEqual(call.value(of: "file"), .list(["torrent"]))
        XCTAssertEqual(call.value(of: "destination"), .rawJSON("\"Downloads/Torrent\""))
        XCTAssertEqual(call.value(of: "create_list"), .bool(false))
    }

    func testTorrentFallsBackWhenDownloadStation2RefusesIt() async throws {
        let caller = ScriptedCaller(catalog: catalogWithDownloadStation2())
        await caller.enqueue("SYNO.DownloadStation2.Task.create", .failure(.malformedResponse(DSMErrorCodes.invalidParameter)))
        try await DownloadStationService(caller: caller).createTask(torrentFile: try smallTorrent(), destination: nil)
        let apis = await caller.calls.map(\.api)
        XCTAssertEqual(apis.last, "SYNO.DownloadStation.Task")
        XCTAssertTrue(apis.contains("SYNO.DownloadStation2.Task"))
    }

    func testTorrentIsNotResentAfterAnUncertainFailure() async throws {
        let caller = ScriptedCaller(catalog: catalogWithDownloadStation2())
        await caller.enqueue("SYNO.DownloadStation2.Task.create", .failure(.timeout))
        do {
            try await DownloadStationService(caller: caller).createTask(torrentFile: try smallTorrent(), destination: "Downloads")
            XCTFail("expected the timeout")
        } catch {
            XCTAssertEqual(error.asDSMError, .timeout)
        }
        let creates = await caller.calls.filter { $0.method == "create" }
        XCTAssertEqual(creates.count, 1, "a create that may have worked is never repeated")
    }

    func testOversizedTorrentIsRejectedWithoutReading() async throws {
        let caller = ScriptedCaller()
        let url = temporaryDirectory().appending(path: "huge.torrent")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(DownloadStationService.maximumTorrentSize + 1))
        try handle.close()
        do {
            try await DownloadStationService(caller: caller).createTask(torrentFile: url, destination: nil)
            XCTFail("expected rejection")
        } catch {
            guard case .malformedResponse = error.asDSMError else { return XCTFail("\(error)") }
        }
        let calls = await caller.calls
        XCTAssertTrue(calls.isEmpty, "nothing was sent")
    }

    func testTaskListDecodingWithStringNumbers() {
        let tasks = (Fixture.payload("ds_tasks_v1")["tasks"]?.array ?? []).compactMap(DownloadStationService.task(from:))
        XCTAssertEqual(tasks.count, 3)
        let bt = tasks[0]
        XCTAssertEqual(bt.status, .downloading)
        XCTAssertEqual(bt.size, 1_000_000)
        XCTAssertEqual(bt.downloaded, 250_000)
        XCTAssertEqual(bt.uploadRate, 200)
        XCTAssertEqual(bt.connectedSeeders, 5)
        XCTAssertEqual(bt.destination, "Downloads/ISOs")
        XCTAssertNil(bt.completedAt, "zero timestamps mean not completed")
        XCTAssertEqual(bt.files.count, 1)
        XCTAssertEqual(tasks[1].sourceType, .https, "HTTP type with https URI")
        XCTAssertEqual(tasks[1].progress, 1)
        XCTAssertEqual(tasks[2].status, .error)
        XCTAssertNil(tasks[2].size, "zero size is unknown, not an invented value")
        XCTAssertEqual(tasks[2].errorDescription, "The link is broken or no longer available.")
    }

    func testNumericAndUnknownStatuses() {
        let numeric = (Fixture.payload("ds_tasks_numeric")["tasks"]?.array ?? []).compactMap(DownloadStationService.task(from:))
        XCTAssertEqual(numeric.map(\.status), [.downloading, .paused, .error, .seeding])
        let unknown = (Fixture.payload("ds_tasks_unknown")["tasks"]?.array ?? []).compactMap(DownloadStationService.task(from:))
        XCTAssertEqual(unknown.count, 2, "tasks without IDs are dropped")
        XCTAssertEqual(unknown[0].status, .unknown)
        XCTAssertEqual(unknown[0].rawStatus, "quantum_entangled", "raw status kept for diagnostics")
        XCTAssertEqual(unknown[1].status, .unknown)
        XCTAssertEqual(unknown[1].title, "missing-status")
    }

    func testPauseResumeDelete() async throws {
        let connection = try await FixtureConnection.make()
        let paused = try await connection.downloads.pause(ids: ["dbid_101"])
        XCTAssertEqual(paused.succeededIDs, ["dbid_101"])
        let pausedStatus = await connection.nas.downloadTaskStatus(id: "dbid_101")
        XCTAssertEqual(pausedStatus, "paused")
        _ = try await connection.downloads.resume(ids: ["dbid_101"])
        let resumedStatus = await connection.nas.downloadTaskStatus(id: "dbid_101")
        XCTAssertEqual(resumedStatus, "downloading")
        let deleted = try await connection.downloads.delete(ids: ["dbid_102", "dbid_missing"])
        XCTAssertEqual(deleted.succeededIDs, ["dbid_102"])
        XCTAssertEqual(deleted.failedIDs, ["dbid_missing"], "per-task failures are reported")
    }

    func testActionResultDecoding() {
        let result = DownloadStationService.actionResult(from: Fixture.payload("ds_action_result"), requested: ["dbid_1", "dbid_9"])
        XCTAssertEqual(result.succeededIDs, ["dbid_1"])
        XCTAssertEqual(result.failedIDs, ["dbid_9"])
    }

    func testDeleteWithDownloadedDataOnlyForSafeTitles() {
        XCTAssertTrue(DownloadStore.isSafeTitle("ubuntu.iso"))
        XCTAssertFalse(DownloadStore.isSafeTitle("../etc"))
        XCTAssertFalse(DownloadStore.isSafeTitle("a/b"))
        XCTAssertFalse(DownloadStore.isSafeTitle(".."))
    }

    func testRateAndETACalculation() {
        var task = DownloadTask(id: "1", title: "t", sourceType: .http, status: .downloading, rawStatus: "downloading",
                                size: 1_000, downloaded: 400, uploaded: nil, downloadRate: 100, uploadRate: nil, destination: nil,
                                createdAt: nil, startedAt: nil, completedAt: nil, connectedPeers: nil, connectedSeeders: nil,
                                connectedLeechers: nil, totalPeers: nil, errorDetail: nil, files: [])
        XCTAssertEqual(task.progress, 0.4)
        XCTAssertEqual(task.eta, 6)
        task.downloadRate = 0
        XCTAssertNil(task.eta, "no ETA without a rate")
        task.downloadRate = 100
        task.status = .paused
        XCTAssertNil(task.eta, "no ETA while paused")
        task.size = nil
        XCTAssertNil(task.progress, "no invented progress without a size")
    }

    func testLinkValidation() {
        let inputs = DownloadSourceInput.parse("""
        magnet:?xt=urn:btih:abc
        https://example.test/a.iso

        ftp://files.example.test/b
        magnet:?dn=missing-hash
        file:///etc/passwd
        not a link
        """)
        XCTAssertEqual(inputs.map(\.kind), [.magnet, .https, .ftp, .invalid("Magnet link is missing its hash"),
                                            .invalid("Link has no host"), .invalid("Not a link")])
    }

    func testPackageUnavailableAndPermissionDenied() async throws {
        let limited = try await FixtureConnection.make(mode: .limitedPermissions, account: "viewer")
        await assertThrows(.apiUnavailable("Download Station")) {
            try await limited.downloads.listTasks()
        }
        let caller = ScriptedCaller()
        await caller.enqueue("SYNO.DownloadStation.Task.list", .failure(.permissionDenied(feature: "Download Station")))
        await assertThrows(.permissionDenied(feature: "Download Station")) {
            try await DownloadStationService(caller: caller).listTasks()
        }
        XCTAssertEqual(ConnectionService.reason(for: .apiUnavailable("Download Station"), package: "Download Station"), .packageNotInstalled("Download Station"))
        XCTAssertEqual(ConnectionService.reason(for: .permissionDenied(feature: nil), package: "Download Station"), .permissionDenied)
    }

    func testFilters() {
        XCTAssertTrue(DownloadFilter.active.includes(.seeding))
        XCTAssertTrue(DownloadFilter.completed.includes(.seeding))
        XCTAssertFalse(DownloadFilter.active.includes(.paused))
        XCTAssertTrue(DownloadFilter.failed.includes(.error))
        XCTAssertFalse(DownloadFilter.failed.includes(.unknown))
    }

    func testSpeedScaleFitsThePeakWithRoundSteps() {
        // Idle: the calm 500 KB/s floor.
        let idle = SpeedScale.fitting(0, binary: false)
        XCTAssertEqual(idle.maximum, 500_000)
        XCTAssertEqual(idle.unit, "KB/s")
        XCTAssertEqual(idle.labels, ["0", "100", "200", "300", "400", "500"])

        // 131 kB/s of seeding still fits the floor.
        XCTAssertEqual(SpeedScale.fitting(131_000, binary: false).maximum, 500_000)

        // 8.8 MB/s rounds up to 10 MB/s, in steps of 2.
        let busy = SpeedScale.fitting(8_800_000, binary: false)
        XCTAssertEqual(busy.maximum, 10_000_000)
        XCTAssertEqual(busy.unit, "MB/s")
        XCTAssertEqual(busy.labels, ["0", "2", "4", "6", "8", "10"])

        // Exactly on a step stays on it; just over moves up.
        XCTAssertEqual(SpeedScale.fitting(1_000_000, binary: false).maximum, 1_000_000)
        XCTAssertEqual(SpeedScale.fitting(1_000_001, binary: false).maximum, 2_000_000)
        XCTAssertEqual(SpeedScale.fitting(1_000_000, binary: false).labels.last, "1")

        // Binary units, and a top that caps rather than overflows.
        let binary = SpeedScale.fitting(3 * 1_048_576, binary: true)
        XCTAssertEqual(binary.maximum, 5 * 1_048_576)
        XCTAssertEqual(binary.unit, "MiB/s")
        XCTAssertEqual(SpeedScale.fitting(1e15, binary: false).unit, "GB/s")
        XCTAssertEqual(SpeedScale.fitting(.nan, binary: false).maximum, 500_000)
    }
}
