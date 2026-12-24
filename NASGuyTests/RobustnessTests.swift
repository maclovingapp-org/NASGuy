import XCTest
@testable import NASGuy

/// Things a NAS, a network or a very large folder can do to the app.
final class RobustnessTests: XCTestCase {
    // MARK: Where credentials go

    func testRedirectsStayOnTheNAS() {
        func follows(_ from: String, _ to: String) -> Bool {
            CertificateTrustEvaluator.mayFollowRedirect(from: URL(string: from)!, to: URL(string: to)!)
        }
        XCTAssertTrue(follows("http://nas.local:5000/webapi/auth.cgi", "https://NAS.local:5001/webapi/auth.cgi"), "to HTTPS on the same NAS")
        XCTAssertTrue(follows("https://nas.local:5001/webapi", "https://nas.local:5001/webapi/"))
        XCTAssertFalse(follows("https://nas.local:5001/webapi", "http://nas.local:5000/webapi"), "never back to HTTP")
        XCTAssertFalse(follows("https://nas.local:5001/webapi", "https://other.example/webapi"))
        XCTAssertFalse(follows("http://nas.local:5000/webapi", "https://nas.local.example/webapi"))
        XCTAssertFalse(follows("https://nas.local/webapi", "file:///etc/passwd"))
        XCTAssertTrue(follows("https://home.quickconnect.to/webapi", "https://home.fr3.quickconnect.to/webapi"))
        XCTAssertFalse(follows("https://home.quickconnect.to/webapi", "https://evilquickconnect.to/webapi"))
        XCTAssertFalse(follows("https://nas.local/webapi", "https://home.quickconnect.to/webapi"))
    }

    func testARefusedPasswordIsNotSentAgainByEveryRefresh() async throws {
        let logins = Counter()
        let catalog = try XCTUnwrap(String(data: Fixture.data("api_info_dsm7"), encoding: .utf8))
        let transport = ScriptedTransport { request in
            if request.api == "SYNO.API.Info" { return Data(catalog.utf8) }
            if request.method == "login" {
                // The password works once, and is changed in DSM afterwards.
                return await logins.increment() == 1
                    ? Data(#"{"success":true,"data":{"sid":"one"}}"#.utf8) : Data(#"{"success":false,"error":{"code":400}}"#.utf8)
            }
            return Data(#"{"success":false,"error":{"code":119}}"#.utf8)
        }
        let client = DSMAPIClient(endpoint: Endpoint(scheme: "https", host: "nas.local", port: 5001), transport: transport)
        try await client.discover()
        let pool = SynologySessionPool(client: client, credentials: SessionCredentials(account: "a", password: Secret("p"), deviceName: "t"), deviceToken: nil)
        _ = try await pool.signIn(context: .fileStation, otp: nil, trustDevice: false)
        for _ in 0..<20 {
            await assertThrows(.invalidCredentials) { try await FileStationService(caller: pool).list(folder: "/a", offset: 0, limit: 1, sort: FileSort()) }
            await assertThrows(.invalidCredentials) { try await DownloadStationService(caller: pool).listTasks() }
        }
        let count = await logins.value
        XCTAssertEqual(count, 2, "Auto Block shuts a Mac out after a few refused sign-ins")
    }

    // MARK: Downloads

    private struct FileTransport: HTTPTransport {
        var body: Data
        var contentType: String
        var isAttachment: Bool
        func invalidate() {}
        func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw DSMError.nasUnreachable }
        func upload(_ request: HTTPRequest, body: MultipartBody, progress: @escaping TransferProgressHandler) async throws -> HTTPResponse { throw DSMError.nasUnreachable }
        func download(_ request: HTTPRequest, into fileURL: URL, progress: @escaping TransferProgressHandler) async throws -> DownloadResult {
            try body.write(to: fileURL)
            return DownloadResult(status: 200, contentType: contentType, bytesWritten: Int64(body.count), expectedLength: nil, isAttachment: isAttachment)
        }
    }

    private func fetch(_ transport: FileTransport, to url: URL) async throws {
        let client = DSMAPIClient(endpoint: Endpoint(scheme: "https", host: "nas.local", port: 5001), transport: transport,
                                  catalog: APICatalog.parse(Fixture.payload("api_info_dsm7")))
        let request = SynologyRequest(api: FileStationService.API.download, method: "download", version: 2, context: .fileStation)
        _ = try await client.download(request, session: nil, into: url, progress: { _, _ in })
    }

    func testAnErrorMessageIsNeverSavedAsTheFile() async throws {
        let url = temporaryDirectory().appending(path: "f")
        let error = Data(#" {"error":{"code":408},"success":false}"#.utf8)
        await assertThrows(.fileNotFound) { try await self.fetch(FileTransport(body: error, contentType: "text/plain", isAttachment: false), to: url) }
        await assertThrows(.fileNotFound) { try await self.fetch(FileTransport(body: error, contentType: "application/json", isAttachment: false), to: url) }
        // The person's own file that happens to look like one.
        try await fetch(FileTransport(body: error, contentType: "application/json", isAttachment: true), to: url)
        XCTAssertEqual(try Data(contentsOf: url), error)
    }

    func testATransferCancelledBeforeItIsWaitedForStillEnds() async {
        let result = SingleResult<Int>()
        result.finish(.failure(CancellationError()))
        result.finish(.success(2))
        do {
            _ = try await withCheckedThrowingContinuation { result.wait(with: $0) }
            XCTFail("Should have thrown")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testAFileThatShrinksWhileItUploadsIsNoticed() async throws {
        let file = temporaryDirectory().appending(path: "log.txt")
        try Data("short".utf8).write(to: file)
        let noticed = expectation(description: "noticed")
        let body = MultipartBody(fields: [], file: .init(fieldName: "file", filename: "log.txt", contentType: "text/plain", fileURL: file, length: 5_000))
        let pump = MultipartStreamPump(body: body) { noticed.fulfill() }
        pump.inputStream.open()
        pump.start()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while pump.inputStream.read(&buffer, maxLength: buffer.count) > 0 {}
        await fulfillment(of: [noticed], timeout: 5)
        XCTAssertTrue(pump.didSourceFail)
    }

    func testAnUploadThatNeverStartedReadingLeavesNothingRunning() async throws {
        let file = temporaryDirectory().appending(path: "big.bin")
        try Data(count: 4 << 20).write(to: file)
        weak var left: MultipartStreamPump?
        do {
            let pump = MultipartStreamPump(body: MultipartBody(fields: [], file: .init(fieldName: "file", filename: "big.bin", contentType: "application/octet-stream",
                                                                                       fileURL: file, length: 4 << 20)))
            left = pump
            pump.start()
            try await Task.sleep(for: .milliseconds(100))
            pump.finish()
        }
        // Its thread holds on to it until it ends.
        for _ in 0..<150 where left != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(left)
    }

    func testPartialFilesOfTheLongestNamesFitAndAreNeverShared() throws {
        let folder = temporaryDirectory()
        let long = folder.appending(path: String(repeating: "n", count: 251) + ".txt")
        let partial = PartialFiles.claim(for: long)
        XCTAssertNoThrow(try Data("x".utf8).write(to: partial))
        XCTAssertNoThrow(try TransferJobs.commit(partialURL: partial, finalURL: long, conflict: .replace))
        PartialFiles.release(partial)

        let first = PartialFiles.claim(for: folder.appending(path: "Notes.txt")), second = PartialFiles.claim(for: folder.appending(path: "notes.txt"))
        XCTAssertNotEqual(first.path.lowercased(), second.path.lowercased(), "both are being written on a disk that ignores capitals")
        PartialFiles.release(first)
        XCTAssertEqual(PartialFiles.claim(for: folder.appending(path: "NOTES.txt")).path.lowercased(), first.path.lowercased(), "free again")
    }

    func testNamesThatAreTheSameOnAMacAreNumbered() {
        let root = URL(filePath: "/tmp/Down", directoryHint: .isDirectory)
        let entries = [
            RemoteFile(path: "/s/Album/Pics", isDirectory: true), RemoteFile(path: "/s/Album/pics", isDirectory: true),
            RemoteFile(path: "/s/Album/Notes.txt", isDirectory: false), RemoteFile(path: "/s/Album/notes.txt", isDirectory: false),
            RemoteFile(path: "/s/Album/a:b", isDirectory: false), RemoteFile(path: "/s/Album/a_b", isDirectory: false),
            RemoteFile(path: "/s/Album/Pics/1.jpg", isDirectory: false), RemoteFile(path: "/s/Album/pics/1.jpg", isDirectory: false),
            RemoteFile(path: "/s/Album/../../etc/passwd", isDirectory: false), RemoteFile(path: "/other/x", isDirectory: false),
        ]
        let layout = FolderLayout(entries: entries, remoteRoot: "/s/Album", root: root)
        XCTAssertEqual(layout.items.map { String($0.local.path.dropFirst("/tmp/Down/".count)) },
                       ["Pics", "pics 2", "Notes.txt", "notes 2.txt", "a_b", "a_b 2", "Pics/1.jpg", "pics 2/1.jpg"])
        XCTAssertEqual(layout.skipped, 2)
        XCTAssertTrue(layout.items.allSatisfy { FilenameSanitizer.isContained($0.local, in: root) })
    }

    func testAFolderDownloadKeepsEveryFile() async throws {
        let destination = temporaryDirectory()
        let folder = RemoteFile(path: "/s/Album", isDirectory: true)
        let entries = (0..<20_000).map { RemoteFile(path: "/s/Album/Folder \($0 % 50)/file \($0).txt", isDirectory: false) }
            + (0..<50).map { RemoteFile(path: "/s/Album/Folder \($0)", isDirectory: true) }
        let start = Date()
        let files = try await FileBrowserStore.prepareFolder(for: folder, entries: entries, in: destination, keepingBoth: true)
        XCTAssertEqual(Set(files.map(\.local)).count, 20_000)
        print("PERF planning a 20,000-file download: \(Date().timeIntervalSince(start)) s")
        let again = try await FileBrowserStore.prepareFolder(for: folder, entries: [], in: destination, keepingBoth: true)
        XCTAssertTrue(again.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appending(path: "Album 2").path))
    }

    // MARK: Uploads

    func testPlanningAnUploadOfManyFolders() async throws {
        let root = temporaryDirectory().appending(path: "Deep")
        for folder in 0..<150 {
            let url = root.appending(path: "f\(folder)/inner", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if folder % 3 != 0 { for file in 0..<5 { try Data().write(to: url.appending(path: "\(file)")) } }
        }
        let plan = await UploadPlanner.plan([root])
        XCTAssertEqual(plan.files.count, 500)
        XCTAssertEqual(Set(plan.directories), Set((0..<150).filter { $0 % 3 == 0 }.flatMap { [["Deep", "f\($0)"], ["Deep", "f\($0)", "inner"]] }),
                       "only folders with nothing in them")
    }

    // MARK: Long lists

    func testListChangesMatchTheRealDifference() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let old = (0..<Int.random(in: 0...40, using: &generator)).map { _ in Int.random(in: 0...60, using: &generator) }
            var new = old
            for _ in 0..<Int.random(in: 0...6, using: &generator) {
                switch Int.random(in: 0...2, using: &generator) {
                case 0: new.insert(Int.random(in: 0...60, using: &generator), at: Int.random(in: 0...new.count, using: &generator))
                case 1: if !new.isEmpty { new.remove(at: Int.random(in: 0..<new.count, using: &generator)) }
                default: if new.count > 1 { new.swapAt(0, new.count - 1) }
                }
            }
            guard let changes = ListChanges.between(old, new) else { return XCTFail("few enough changes to show") }
            var result = old
            for index in changes.removed.reversed() { result.remove(at: index) }
            let target = new
            for index in changes.inserted { result.insert(target[index], at: index) }
            XCTAssertEqual(result, new)
        }
    }

    func testChangesInAFolderOfFiftyThousandAreFoundAtOnce() {
        let all = (0..<50_000).map { "/photo/IMG_\($0).jpg" }
        let start = Date()
        XCTAssertNil(ListChanges.between(all, Array(all.prefix(500))), "back to the first page")
        XCTAssertNil(ListChanges.between(all, all.reversed()), "sorted the other way")
        XCTAssertNil(ListChanges.between(all, all.map { $0 + "x" }))
        var fewer = all
        fewer.remove(at: 25_000)
        XCTAssertEqual(ListChanges.between(all, fewer), ListChanges(removed: [25_000], inserted: []))
        let time = Date().timeIntervalSince(start)
        print("PERF 50,000-row changes: \(time) s")
        XCTAssertLessThan(time, 10)
    }

    func testAListingOfFiftyThousandItemsIsRead() throws {
        let entry = #"{"path":"/photo/IMG.jpg","name":"IMG.jpg","isdir":false,"additional":{"size":123456,"time":{"mtime":1700000000},"owner":{"user":"a"},"perm":{"posix":755}}}"#
        let body = Data((#"{"success":true,"data":{"total":50000,"files":["# + Array(repeating: entry, count: 50_000).joined(separator: ",") + "]}}").utf8)
        let start = Date()
        let files = try SynologyResponse.decode(body, api: "SYNO.FileStation.List")["files"]?.array?.compactMap { FileStationService.file(from: $0, isShare: false) }
        print("PERF reading a 50,000-item listing: \(Date().timeIntervalSince(start)) s")
        XCTAssertEqual(files?.count, 50_000)
        XCTAssertEqual(files?.last?.size, 123_456)
    }

    func testNumbersAndFlagsKeepTheirTypes() throws {
        let value = try JSONValue.parse(Data(#"[1, 1.0, 1.5, true, false, null, "1", 9223372036854775807, 9223372036854775808, {"a": []}]"#.utf8))
        XCTAssertEqual(value, .array([.int(1), .int(1), .double(1.5), .bool(true), .bool(false), .null, .string("1"), .int(.max),
                                      .double(9_223_372_036_854_775_808), .object(["a": .array([])])]))
        XCTAssertThrowsError(try JSONValue.parse(Data(#"{"a":"#.utf8)))
        XCTAssertThrowsError(try JSONValue.parse(Data()))
        let deep = Data((String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)).utf8)
        XCTAssertThrowsError(try JSONValue.parse(deep), "refused, not a crash")
    }

    // MARK: Thumbnails

    func testThumbnailsNobodyWaitsForAreNotFetched() async throws {
        let caller = SlowThumbnails()
        let loader = ThumbnailLoader(files: FileStationService(caller: caller))
        let passedOver = (0..<500).map { index in Task { await loader.thumbnail(for: "/photo/\(index).jpg") } }
        try await Task.sleep(for: .milliseconds(100))
        passedOver.forEach { $0.cancel() }
        let shown = await loader.thumbnail(for: "/photo/shown.jpg")
        XCTAssertEqual(shown, Data("thumb".utf8))
        let fetched = await caller.fetched
        XCTAssertLessThan(fetched, 20, "only those already under way, and the one on screen")
        // Two views of the same picture: one going away doesn't take it from the other.
        let one = Task { await loader.thumbnail(for: "/photo/both.jpg") }, other = Task { await loader.thumbnail(for: "/photo/both.jpg") }
        try await Task.sleep(for: .milliseconds(10))
        one.cancel()
        let kept = await other.value
        XCTAssertNotNil(kept)
    }

    // MARK: Saved connections

    func testASecondUnreadableFileIsKeptToo() throws {
        let folder = temporaryDirectory()
        let repository = ProfileRepository(directory: folder)
        for text in ["broken one", "broken two"] {
            try Data(text.utf8).write(to: folder.appending(path: "profiles.json"))
            XCTAssertTrue(repository.load().profiles.isEmpty)
            repository.save(.init())
        }
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("unreadable") }
        XCTAssertEqual(kept.count, 2)
    }
}

/// Answers every thumbnail after a moment.
private actor SlowThumbnails: DSMCalling {
    private(set) var fetched = 0
    private let catalog = APICatalog.parse(Fixture.payload("api_info_dsm7"))
    func call(_ request: SynologyRequest) async throws -> JSONValue { .null }
    func negotiate(_ api: String, supported: ClosedRange<Int>) async throws -> Int { supported.upperBound }
    func descriptor(for api: String) async -> APIDescriptor? { catalog.descriptor(for: api) }
    func upload(_ request: SynologyRequest, file: MultipartBody.FilePart, progress: @escaping TransferProgressHandler) async throws -> JSONValue { .null }
    func download(_ request: SynologyRequest, into fileURL: URL, progress: @escaping TransferProgressHandler) async throws -> DownloadResult {
        fetched += 1
        try await Task.sleep(for: .milliseconds(300))
        try Data("thumb".utf8).write(to: fileURL)
        return DownloadResult(status: 200, contentType: "image/jpeg", bytesWritten: 5, expectedLength: 5)
    }
}

@MainActor
final class ManyTransfersTests: XCTestCase {
    func testTenThousandTransfersAreOneBatch() async throws {
        let store = TransferStore(coordinator: TransferCoordinator(limit: 6), repository: TransferHistoryRepository(directory: temporaryDirectory()))
        var finished: [(failures: Int, total: Int)] = []
        store.onDownloadsFinished = { finished.append(($0, $1)) }
        let batch = UUID(), count = 10_000
        let start = Date()
        store.enqueue((0..<count).map { index in
            TransferJob(record: TransferRecord(batchID: batch, profileID: UUID(), direction: .download, source: "s", destination: "d",
                                               filename: "\(index)", totalBytes: 10)) { _ in if index % 1_000 == 0 { throw DSMError.fileNotFound } }
        })
        while finished.isEmpty, Date().timeIntervalSince(start) < 60 { try await Task.sleep(for: .milliseconds(20)) }
        print("PERF 10,000 transfers: \(Date().timeIntervalSince(start)) s")
        XCTAssertEqual(finished.count, 1)
        XCTAssertEqual(finished.first?.total, count)
        XCTAssertEqual(finished.first?.failures, 10)
        XCTAssertEqual(store.activeCount, 0)
        XCTAssertEqual(store.failedCount, 10)
        XCTAssertNil(store.overallFraction)
        XCTAssertEqual(store.history.count, TransferHistoryRepository.capacity)
        store.clearFinished()
        while !store.visible.isEmpty, Date().timeIntervalSince(start) < 90 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(store.visible.isEmpty)
        XCTAssertEqual(store.failedCount, 0)
    }
}
