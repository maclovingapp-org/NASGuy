import XCTest
@testable import NASGuy

/// Multipart construction, streaming, sanitization, path traversal,
/// collisions, and the transfer coordinator.
final class TransferTests: XCTestCase {
    // MARK: Multipart

    func testMultipartLayoutPutsFileLastWithContentLength() throws {
        let directory = temporaryDirectory()
        let file = directory.appending(path: "Q3 “draft”.txt")
        try Data("hello world".utf8).write(to: file)
        let body = MultipartBody(fields: [("api", "SYNO.FileStation.Upload"), ("path", "/Projects/日本語")],
                                 file: .init(fieldName: "file", filename: "Q3 \"draft\".txt", contentType: "application/octet-stream",
                                             fileURL: file, length: 11), boundary: "BOUNDARY")
        let head = String(decoding: body.head, as: UTF8.self)
        XCTAssertTrue(head.hasPrefix("--BOUNDARY\r\nContent-Disposition: form-data; name=\"api\""))
        XCTAssertTrue(head.contains("/Projects/日本語"))
        XCTAssertTrue(head.hasSuffix("filename=\"Q3 %22draft%22.txt\"\r\nContent-Type: application/octet-stream\r\n\r\n"), "quotes are escaped")
        let fileRange = try XCTUnwrap(head.range(of: "name=\"file\""))
        XCTAssertGreaterThan(fileRange.lowerBound, try XCTUnwrap(head.range(of: "name=\"path\"")).lowerBound, "file part comes last")
        XCTAssertEqual(String(decoding: body.tail, as: UTF8.self), "\r\n--BOUNDARY--\r\n")
        XCTAssertEqual(body.contentLength, Int64(body.head.count + 11 + body.tail.count))
    }

    func testStreamPumpDeliversExactBytesInBoundedChunks() throws {
        let directory = temporaryDirectory()
        let file = directory.appending(path: "big.bin")
        var pattern = Data()
        for index in 0..<(3 * 1024 * 1024 / 4) { withUnsafeBytes(of: UInt32(index).littleEndian) { pattern.append(contentsOf: $0) } }
        try pattern.write(to: file)
        let body = MultipartBody(fields: [("a", "b")], file: .init(fieldName: "file", filename: "big.bin", contentType: "application/octet-stream",
                                                                    fileURL: file, length: Int64(pattern.count)))
        let pump = MultipartStreamPump(body: body)
        let stream = pump.inputStream
        stream.open()
        pump.start()
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var largestRead = 0
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            largestRead = max(largestRead, read)
            received.append(buffer, count: read)
        }
        stream.close()
        XCTAssertEqual(Int64(received.count), body.contentLength)
        XCTAssertLessThanOrEqual(largestRead, MultipartStreamPump.chunkSize)
        XCTAssertEqual(received.prefix(body.head.count), body.head)
        XCTAssertEqual(received.dropFirst(body.head.count).prefix(pattern.count), pattern)
        XCTAssertEqual(received.suffix(body.tail.count), body.tail)
    }

    // MARK: Sanitization & traversal

    func testFilenameSanitization() {
        XCTAssertEqual(FilenameSanitizer.sanitize("a/b:c\\d"), "a_b_c_d")
        XCTAssertEqual(FilenameSanitizer.sanitize(".."), "Untitled")
        XCTAssertEqual(FilenameSanitizer.sanitize("   "), "Untitled")
        XCTAssertEqual(FilenameSanitizer.sanitize("..hidden"), "_hidden")
        XCTAssertEqual(FilenameSanitizer.sanitize("evil\u{202E}txt.exe"), "evil_txt.exe", "bidi overrides are neutralized")
        XCTAssertEqual(FilenameSanitizer.sanitize("tab\tname"), "tab_name")
        XCTAssertEqual(FilenameSanitizer.sanitize("Café ☕️ “notes”.txt"), "Café ☕️ “notes”.txt", "ordinary Unicode is kept")
        let long = String(repeating: "é", count: 300) + ".pdf"
        let truncated = FilenameSanitizer.sanitize(long)
        XCTAssertLessThanOrEqual(truncated.utf8.count, 255)
        XCTAssertTrue(truncated.hasSuffix(".pdf"))
    }

    func testRemotePathsCannotEscapeDestination() throws {
        let root = temporaryDirectory()
        XCTAssertThrowsError(try FilenameSanitizer.relativeComponents(remotePath: "/Other/secret.txt", remoteRoot: "/Projects"))
        XCTAssertThrowsError(try FilenameSanitizer.relativeComponents(remotePath: "/Projects/../etc/passwd", remoteRoot: "/Projects"))
        let components = try FilenameSanitizer.relativeComponents(remotePath: "/Projects/NAS Guy/Design/icon.png", remoteRoot: "/Projects/NAS Guy")
        XCTAssertEqual(components, ["Design", "icon.png"])
        let local = try FilenameSanitizer.destination(components: components, in: root, isDirectory: false)
        XCTAssertTrue(FilenameSanitizer.isContained(local, in: root))
        let sneaky = try FilenameSanitizer.destination(for: "../../escape.txt", in: root)
        XCTAssertTrue(FilenameSanitizer.isContained(sneaky, in: root), "separators are neutralized, so it stays inside")
        XCTAssertEqual(sneaky.lastPathComponent, "__.._escape.txt")
    }

    func testCollisionHandlingReplaceKeepBothSkip() throws {
        let root = temporaryDirectory()
        let final = root.appending(path: "Report.pdf")
        try Data("old".utf8).write(to: final)

        let partial1 = FilenameSanitizer.partialURL(for: final)
        try Data("new".utf8).write(to: partial1)
        try TransferJobs.commit(partialURL: partial1, finalURL: final, conflict: .keepBoth)
        XCTAssertEqual(try String(contentsOf: final, encoding: .utf8), "old")
        XCTAssertEqual(try String(contentsOf: root.appending(path: "Report 2.pdf"), encoding: .utf8), "new")

        let partial2 = FilenameSanitizer.partialURL(for: final)
        try Data("newest".utf8).write(to: partial2)
        try TransferJobs.commit(partialURL: partial2, finalURL: final, conflict: .replace)
        XCTAssertEqual(try String(contentsOf: final, encoding: .utf8), "newest")
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial2.path), "partial file consumed atomically")

        XCTAssertEqual(FilenameSanitizer.uniqueName("a.txt", existing: ["a.txt", "a 2.txt"]), "a 3.txt")
        XCTAssertEqual(FilenameSanitizer.uniqueName("Folder", existing: ["Folder"]), "Folder 2")
    }

    // MARK: Streaming transfers through the fixture NAS

    func testDownloadStreamsIntoPartialFileThenCommits() async throws {
        let connection = try await FixtureConnection.make()
        let root = temporaryDirectory()
        let final = root.appending(path: "Budget 2026.xlsx")
        let coordinator = TransferCoordinator(limit: 2)
        let record = TransferRecord(profileID: UUID(), direction: .download, source: "/Documents/Budget 2026.xlsx",
                                    destination: root.path, filename: final.lastPathComponent, totalBytes: 64_220)
        await coordinator.enqueue(record, work: TransferJobs.download(files: connection.files, remotePath: "/Documents/Budget 2026.xlsx",
                                                                      localURL: final, conflict: .keepBoth))
        let done = await waitUntil { await coordinator.record(record.id)?.state == .completed }
        XCTAssertTrue(done)
        let size = try FileManager.default.attributesOfItem(atPath: final.path)[.size] as? Int
        XCTAssertEqual(size, 64_220)
        XCTAssertFalse(FileManager.default.fileExists(atPath: FilenameSanitizer.partialURL(for: final).path))
    }

    func testUploadStreamsAndDetectsConflicts() async throws {
        let connection = try await FixtureConnection.make()
        let root = temporaryDirectory()
        let local = root.appending(path: "Budget 2026.xlsx")
        try Data(repeating: 7, count: 300_000).write(to: local)
        await assertThrows(.fileConflict(name: "Budget 2026.xlsx")) {
            try await connection.files.upload(fileURL: local, remoteName: "Budget 2026.xlsx", to: "/Documents", conflict: nil,
                                              modificationDate: nil, progress: { _, _ in })
        }
        try await connection.files.upload(fileURL: local, remoteName: "Budget 2026.xlsx", to: "/Documents", conflict: .replace,
                                          modificationDate: .now, progress: { _, _ in })
        let replaced = await connection.nas.node(at: "/Documents/Budget 2026.xlsx")
        XCTAssertEqual(replaced?.size, 300_000)
        try await connection.files.upload(fileURL: local, remoteName: "Nested Upload.bin", to: "/Projects/New Folder/Deep", conflict: nil,
                                          modificationDate: nil, progress: { _, _ in })
        let nested = await connection.nas.node(at: "/Projects/New Folder/Deep/Nested Upload.bin")
        XCTAssertNotNil(nested, "create_parents builds the folder tree for recursive uploads")
    }

    func testUnreadableLocalFileFailsBeforeUpload() async throws {
        let connection = try await FixtureConnection.make()
        let missing = temporaryDirectory().appending(path: "missing.txt")
        await assertThrows(.localFileUnreadable(name: "missing.txt")) {
            try await connection.files.upload(fileURL: missing, remoteName: "missing.txt", to: "/Documents", conflict: nil,
                                              modificationDate: nil, progress: { _, _ in })
        }
    }

    func testUploadPlannerWalksFoldersAndReportsEmptyDirectories() async throws {
        let root = temporaryDirectory()
        let folder = root.appending(path: "Album")
        try FileManager.default.createDirectory(at: folder.appending(path: "Sub/Empty"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: folder.appending(path: "one.txt"))
        try Data("b".utf8).write(to: folder.appending(path: "Sub/two.txt"))
        let single = root.appending(path: "single.txt")
        try Data("c".utf8).write(to: single)
        let plan = await UploadPlanner.plan([folder, single, root.appending(path: "ghost.txt")])
        XCTAssertEqual(Set(plan.files.map { $0.relativeComponents.joined(separator: "/") }), ["Album/one.txt", "Album/Sub/two.txt", "single.txt"])
        XCTAssertEqual(plan.directories, [["Album", "Sub", "Empty"]], "only folders with no files need explicit creation")
        XCTAssertEqual(plan.unreadable.map(\.lastPathComponent), ["ghost.txt"], "per-item failure, not a batch failure")
    }

    // MARK: Coordinator

    func testConcurrencyLimitIsRespected() async throws {
        let coordinator = TransferCoordinator(limit: 2)
        let gate = Gate()
        for index in 0..<5 {
            let record = TransferRecord(profileID: UUID(), direction: .upload, source: "s", destination: "d", filename: "f\(index)", totalBytes: 10)
            await coordinator.enqueue(record) { _ in
                await gate.enter()
                try await Task.sleep(for: .milliseconds(80))
                await gate.leave()
            }
        }
        _ = await waitUntil { await coordinator.activeCount == 0 }
        let peak = await gate.peak
        XCTAssertEqual(peak, 2)
        let limit = await coordinator.limit
        XCTAssertEqual(limit, 2)
        await coordinator.setLimit(99)
        let clamped = await coordinator.limit
        XCTAssertEqual(clamped, TransferCoordinator.limitRange.upperBound, "limits stay within safe bounds")
    }

    func testCancellationAndRetry() async throws {
        let coordinator = TransferCoordinator(limit: 1)
        let running = TransferRecord(profileID: UUID(), direction: .download, source: "s", destination: "d", filename: "slow", totalBytes: 100)
        let queued = TransferRecord(profileID: UUID(), direction: .download, source: "s", destination: "d", filename: "queued", totalBytes: 100)
        await coordinator.enqueue(running) { reporter in
            for step in 1...100 {
                try await Task.sleep(for: .milliseconds(20))
                reporter.report(completed: Int64(step), total: 100)
            }
        }
        await coordinator.enqueue(queued) { _ in }
        _ = await waitUntil { await coordinator.record(running.id)?.state == .running }
        await coordinator.cancel(queued.id)
        let queuedState = await coordinator.record(queued.id)?.state
        XCTAssertEqual(queuedState, .cancelled, "queued transfers cancel immediately")
        await coordinator.cancel(running.id)
        let cancelled = await waitUntil { await coordinator.record(running.id)?.state == .cancelled }
        XCTAssertTrue(cancelled)

        let failing = TransferRecord(profileID: UUID(), direction: .upload, source: "s", destination: "d", filename: "flaky", totalBytes: 1)
        let attempts = Counter()
        await coordinator.enqueue(failing) { _ in
            if await attempts.increment() == 1 { throw DSMError.timeout }
        }
        _ = await waitUntil { await coordinator.record(failing.id)?.state == .failed }
        let failed = await coordinator.record(failing.id)
        XCTAssertEqual(failed?.failureTitle, DSMError.timeout.presentation.title)
        XCTAssertEqual(failed?.isRecoverable, true)
        let attemptsBeforeRetry = await attempts.value
        XCTAssertEqual(attemptsBeforeRetry, 1, "failures are never retried automatically")
        await coordinator.retry(failing.id)
        let succeeded = await waitUntil { await coordinator.record(failing.id)?.state == .completed }
        XCTAssertTrue(succeeded)
    }

    func testProgressReportsSpeedAndFraction() async throws {
        let coordinator = TransferCoordinator(limit: 1)
        let record = TransferRecord(profileID: UUID(), direction: .download, source: "s", destination: "d", filename: "f", totalBytes: 1_000_000)
        await coordinator.enqueue(record) { reporter in
            for step in 1...10 {
                try await Task.sleep(for: .milliseconds(60))
                reporter.report(completed: Int64(step) * 50_000, total: 1_000_000)
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        let sawProgress = await waitUntil { (await coordinator.record(record.id)?.bytesPerSecond ?? 0) > 0 }
        XCTAssertTrue(sawProgress)
        let snapshot = await coordinator.record(record.id)
        XCTAssertNotNil(snapshot?.fraction)
        XCTAssertNotNil(snapshot?.remainingTime)
    }
}

actor Gate {
    private var current = 0
    private(set) var peak = 0
    func enter() { current += 1; peak = max(peak, current) }
    func leave() { current -= 1 }
}

actor Counter {
    private(set) var value = 0
    func increment() -> Int { value += 1; return value }
}
