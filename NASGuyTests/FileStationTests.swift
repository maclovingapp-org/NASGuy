import XCTest
@testable import NASGuy

/// File Station listing, sorting, pagination, unusual names, search,
/// background operations, and share links.
final class FileStationTests: XCTestCase {
    // MARK: Listing

    func testSharedFolderListing() async throws {
        let connection = try await FixtureConnection.make()
        let page = try await connection.files.listShares(offset: 0, limit: 100, sort: FileSort())
        XCTAssertEqual(page.total, 5)
        XCTAssertTrue(page.items.allSatisfy { $0.isShare && $0.isDirectory })
        XCTAssertEqual(page.items.first?.kind, "Shared Folder")
    }

    func testDirectoryPaginationUsesServerOffsets() async throws {
        let connection = try await FixtureConnection.make()
        let first = try await connection.files.list(folder: "/Projects/Generated Reports", offset: 0, limit: 500, sort: FileSort())
        XCTAssertEqual(first.total, 1_250)
        XCTAssertEqual(first.items.count, 500)
        let third = try await connection.files.list(folder: "/Projects/Generated Reports", offset: 1_000, limit: 500, sort: FileSort())
        XCTAssertEqual(third.items.count, 250)
        XCTAssertEqual(third.items.first?.name, "Report 1001.csv")
        XCTAssertTrue(Set(first.items.map(\.path)).isDisjoint(with: third.items.map(\.path)))
    }

    func testServerSortingAndFoldersFirstFilters() async throws {
        let connection = try await FixtureConnection.make()
        let bySizeDesc = try await connection.files.list(folder: "/Documents", offset: 0, limit: 50,
                                                         sort: FileSort(field: .size, ascending: false), filter: .files)
        let sizes = bySizeDesc.items.compactMap(\.size)
        XCTAssertEqual(sizes, sizes.sorted(by: >))
        let directories = try await connection.files.list(folder: "/Documents", offset: 0, limit: 50, sort: FileSort(), filter: .directories)
        XCTAssertEqual(directories.items.map(\.name), ["Contracts"])
        XCTAssertTrue(directories.items.allSatisfy(\.isDirectory))
        let files = try await connection.files.list(folder: "/Documents", offset: 0, limit: 50, sort: FileSort(), filter: .files)
        XCTAssertFalse(files.items.contains(where: \.isDirectory))
        let names = files.items.map(\.name)
        XCTAssertEqual(names, names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, "stable name order")
    }

    func testEmptyFolder() async throws {
        let connection = try await FixtureConnection.make()
        let page = try await connection.files.list(folder: "/Projects/Empty Folder", offset: 0, limit: 100, sort: FileSort())
        XCTAssertEqual(page.total, 0)
        XCTAssertTrue(page.items.isEmpty)
    }

    func testUnicodeEmojiSpacesQuotesAndNonLatinPathsRoundTrip() async throws {
        let connection = try await FixtureConnection.make()
        let japanese = try await connection.files.list(folder: "/Projects/日本語フォルダ", offset: 0, limit: 10, sort: FileSort())
        XCTAssertEqual(japanese.items.map(\.name), ["資料.pdf"])
        let documents = try await connection.files.list(folder: "/Documents", offset: 0, limit: 50, sort: FileSort())
        let names = Set(documents.items.map(\.name))
        XCTAssertTrue(names.contains("Café ☕️ notes.txt"))
        XCTAssertTrue(names.contains("Q3 “draft” plan.docx"))
        XCTAssertTrue(names.contains("Report \"final\" v2.txt"))
        let quoted = try await connection.files.info(paths: ["/Documents/Report \"final\" v2.txt", "/Projects/🚀 Launch Plan.key"])
        XCTAssertEqual(quoted.count, 2)
        // Names with commas survive multi-path requests.
        let folder = try await connection.files.createFolder(in: "/Projects", name: "Plans, v2 “final” 🚀")
        XCTAssertEqual(folder.name, "Plans, v2 “final” 🚀")
        let renamed = try await connection.files.rename(path: folder.path, to: "Plans — 最終")
        XCTAssertEqual(renamed.path, "/Projects/Plans — 最終")
    }

    func testTolerantEntryMappingAndMissingOptionalFields() {
        let entries = Fixture.payload("filestation_list_v2")["files"]?.array ?? []
        let files = entries.compactMap { FileStationService.file(from: $0, isShare: false) }
        XCTAssertEqual(files.count, 3)
        XCTAssertTrue(files[0].isDirectory)
        XCTAssertNil(files[0].size, "folder sizes are not reported as zero")
        XCTAssertEqual(files[1].size, 123_456, "string sizes are accepted")
        XCTAssertEqual(files[1].posixPermissions, 644)
        XCTAssertEqual(files[1].permissionString, "rw-r--r--")
        XCTAssertFalse(files[2].isDirectory, "\"0\" is read as false")
        XCTAssertEqual(files[2].modified, Date(timeIntervalSince1970: 1_780_000_200))
        XCTAssertEqual(files[2].size, 9_000_000_000)

        let sparse = (Fixture.payload("filestation_list_missing")["files"]?.array ?? []).compactMap { FileStationService.file(from: $0, isShare: false) }
        XCTAssertEqual(sparse.map(\.path), ["/Share/bare.txt", "/Share/nulls.bin"], "entries without a path are dropped")
        XCTAssertEqual(sparse[1].name, "nulls.bin")
        XCTAssertNil(sparse[1].modified)
        XCTAssertNil(sparse[1].owner)
    }

    func testRemotePathHelpers() {
        XCTAssertEqual(RemotePath.parent(of: "/a/b/c.txt"), "/a/b")
        XCTAssertEqual(RemotePath.parent(of: "/a"), "/")
        XCTAssertEqual(RemotePath.join("/", "a"), "/a")
        XCTAssertEqual(RemotePath.breadcrumbs("/a/b").map(\.path), ["/", "/a", "/a/b"])
        XCTAssertTrue(RemotePath.isWithin("/a/b", ancestor: "/a"))
        XCTAssertFalse(RemotePath.isWithin("/ab", ancestor: "/a"))
    }

    // MARK: Search

    func testSearchFindsMatchesAndCleansUp() async throws {
        let connection = try await FixtureConnection.make()
        let session = SearchSession(generation: 1, query: "report 00", files: connection.files)
        let updates = UpdateCollector()
        try await session.run(folders: ["/Projects"]) { await updates.add($0) }
        let last = await updates.last
        let final = try XCTUnwrap(last)
        XCTAssertTrue(final.finished)
        XCTAssertGreaterThan(final.total, 0)
        XCTAssertTrue(final.results.allSatisfy { $0.name.lowercased().contains("report 00") })
        await session.close()
        let log = await connection.nas.requestLog
        XCTAssertTrue(log.contains("SYNO.FileStation.Search.stop"))
        XCTAssertTrue(log.contains("SYNO.FileStation.Search.clean"))
    }

    func testSearchPaginationLoadsMore() async throws {
        let connection = try await FixtureConnection.make()
        let session = SearchSession(generation: 1, query: "report", files: connection.files)
        try await session.run(folders: ["/Projects/Generated Reports"]) { _ in }
        let hasMore = await session.hasMore
        XCTAssertTrue(hasMore)
        let more = try await session.loadMore()
        XCTAssertEqual(more.results.count, SearchSession.pageSize * 2)
        XCTAssertEqual(Set(more.results.map(\.path)).count, more.results.count)
        await session.close()
    }

    func testSearchCancellationStopsServerTask() async throws {
        let connection = try await FixtureConnection.make()
        await connection.nas.setLatency(.milliseconds(40))
        let session = SearchSession(generation: 1, query: "report", files: connection.files)
        let task = Task { try await session.run(folders: ["/Projects"]) { _ in } }
        try await Task.sleep(for: .milliseconds(60))
        task.cancel()
        await session.close()
        _ = await task.result
        let log = await connection.nas.requestLog
        XCTAssertTrue(log.contains("SYNO.FileStation.Search.start"))
        XCTAssertTrue(log.contains("SYNO.FileStation.Search.clean"), "cancelled searches release the server task")
    }

    @MainActor
    func testStaleSearchResultsNeverReplaceNewerOnes() async throws {
        let connection = try await FixtureConnection.make()
        let coordinator = SearchCoordinator(debounce: .milliseconds(10))
        let log = AppliedLog()
        coordinator.search(query: "budget", folders: ["/"], files: connection.files, apply: { update in
            log.entries.append((update.generation, update.results.first?.name ?? ""))
        }, failed: { _ in })
        let staleGeneration = coordinator.generation
        coordinator.search(query: "lease", folders: ["/Documents"], files: connection.files, apply: { update in
            log.entries.append((update.generation, update.results.first?.name ?? ""))
        }, failed: { _ in })
        let current = coordinator.generation
        let finished = await waitUntil { await MainActor.run { log.entries.contains { $0.generation == current } } }
        XCTAssertTrue(finished)
        XCTAssertFalse(log.entries.contains { $0.generation == staleGeneration }, "the superseded search never applied results")
        XCTAssertTrue(log.entries.allSatisfy { $0.name.contains("Lease") })
        coordinator.cancel()
    }

    // MARK: Background operations

    func testCopyProgressesAndCompletes() async throws {
        let connection = try await FixtureConnection.make()
        let taskID = try await connection.files.startCopyMove(paths: ["/Documents/Budget 2026.xlsx"], destination: "/Backups", move: false, overwrite: nil)
        let first = try await connection.files.copyMoveStatus(taskID: taskID)
        XCTAssertFalse(first.finished)
        XCTAssertEqual(try XCTUnwrap(first.progress), 1.0 / 3, accuracy: 0.01)
        _ = try await connection.files.copyMoveStatus(taskID: taskID)
        let done = try await connection.files.copyMoveStatus(taskID: taskID)
        XCTAssertTrue(done.finished)
        let copied = await connection.nas.node(at: "/Backups/Budget 2026.xlsx")
        let original = await connection.nas.node(at: "/Documents/Budget 2026.xlsx")
        XCTAssertNotNil(copied)
        XCTAssertNotNil(original)
    }

    func testMoveConflictIsReportedNotSilentlyReplaced() async throws {
        let connection = try await FixtureConnection.make()
        _ = try await connection.files.createFolder(in: "/Backups", name: "Contracts")
        let taskID = try await connection.files.startCopyMove(paths: ["/Documents/Contracts"], destination: "/Backups", move: true, overwrite: nil)
        await assertThrows(.fileConflict(name: "Contracts")) {
            try await connection.files.copyMoveStatus(taskID: taskID)
        }
        let source = await connection.nas.node(at: "/Documents/Contracts")
        XCTAssertNotNil(source, "nothing moved")
        // The user's explicit choice to replace is a new request.
        let replace = try await connection.files.startCopyMove(paths: ["/Documents/Contracts"], destination: "/Backups", move: true, overwrite: true)
        for _ in 0..<3 { _ = try await connection.files.copyMoveStatus(taskID: replace) }
        let moved = await connection.nas.node(at: "/Backups/Contracts/Lease 2026.pdf")
        XCTAssertNotNil(moved)
    }

    func testDeleteReportsPartialFailure() async throws {
        let connection = try await FixtureConnection.make()
        let taskID = try await connection.files.startDelete(paths: ["/Backups/database-2026-09-01.sql.gz", "/Backups/locked-snapshot.bin"])
        var status = try await connection.files.deleteStatus(taskID: taskID)
        while !status.finished { status = try await connection.files.deleteStatus(taskID: taskID) }
        XCTAssertEqual(status.failedPaths, ["/Backups/locked-snapshot.bin"])
        let deleted = await connection.nas.node(at: "/Backups/database-2026-09-01.sql.gz")
        let locked = await connection.nas.node(at: "/Backups/locked-snapshot.bin")
        XCTAssertNil(deleted)
        XCTAssertNotNil(locked)
    }

    func testStatusDecodingFromFixtures() {
        let running = FileStationService.status(from: Fixture.payload("copymove_status_running"))
        XCTAssertFalse(running.finished)
        XCTAssertEqual(running.progress, 0.42)
        XCTAssertEqual(running.processedBytes, 420)
        let partial = FileStationService.status(from: Fixture.payload("delete_status_partial"))
        XCTAssertTrue(partial.finished)
        XCTAssertEqual(partial.progress, 1, "percent values are normalized")
        XCTAssertEqual(partial.failedPaths, ["/Backups/locked.bin"])
    }

    func testAffectedDirectories() {
        let move = FileOperation(id: UUID(), kind: .move, itemCount: 1, sourcePaths: ["/a/x"], destinationPath: "/b", state: .running, startedAt: .now)
        XCTAssertEqual(move.affectedDirectories, ["/a", "/b"])
        let copy = FileOperation(id: UUID(), kind: .copy, itemCount: 1, sourcePaths: ["/a/x"], destinationPath: "/b", state: .running, startedAt: .now)
        XCTAssertEqual(copy.affectedDirectories, ["/b"])
    }

    // MARK: Share links

    func testShareLinkCreationWithOptions() async throws {
        let connection = try await FixtureConnection.make()
        let options = await connection.files.shareLinkOptions()
        XCTAssertEqual(options?.supportsPassword, true)
        let links = try await connection.files.createShareLinks(paths: ["/Documents/Budget 2026.xlsx", "/Documents/Contracts"],
                                                                 password: "s3cret", expires: Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertEqual(links.count, 2)
        XCTAssertTrue(links.allSatisfy(\.hasPassword))
        XCTAssertNotNil(links.first?.expires)
    }

    func testShareLinkDecodingSkipsFailedEntries() {
        let links = FileStationService.shareLinks(from: Fixture.payload("share_links"))
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(links[0].name, "Budget.xlsx")
        XCTAssertTrue(links[0].hasPassword)
        XCTAssertNotNil(links[0].expires)
        XCTAssertEqual(links[1].name, "Notes.md", "name falls back to the path")
        XCTAssertFalse(links[1].hasPassword, "missing has_password isn't invented")
    }

    func testShareLinkPermissionDenied() async {
        let caller = ScriptedCaller()
        await caller.enqueue("SYNO.FileStation.Sharing.create", .failure(.permissionDenied(feature: "share links")))
        await assertThrows(.permissionDenied(feature: "share links")) {
            try await FileStationService(caller: caller).createShareLinks(paths: ["/a"], password: nil, expires: nil)
        }
    }
}

/// Collects search updates across isolation domains.
actor UpdateCollector {
    private(set) var updates: [SearchSession.Update] = []
    func add(_ update: SearchSession.Update) { updates.append(update) }
    var last: SearchSession.Update? { updates.last }
}

@MainActor
final class AppliedLog {
    var entries: [(generation: Int, name: String)] = []
}
