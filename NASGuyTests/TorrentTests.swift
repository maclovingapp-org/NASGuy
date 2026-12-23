import CryptoKit
import XCTest
@testable import NASGuy

/// The torrent window's data: files, trackers, peers, settings and identity,
/// through the Download Station 2 APIs against the fixture NAS.
final class TorrentTests: XCTestCase {
    private func service() async throws -> (TorrentService, FixtureConnection) {
        let connection = try await FixtureConnection.make()
        return (TorrentService(caller: connection.pool), connection)
    }

    func testListsEveryFileOfABigTorrentAcrossPages() async throws {
        let (service, _) = try await service()
        let files = try await service.files(taskID: "dbid_108")
        XCTAssertEqual(files.count, 266)
        XCTAssertEqual(Set(files.map(\.index)).count, 266, "every file keeps its own index")
        XCTAssertEqual(files.first?.folder, "Season 1")
        XCTAssertEqual(files.first?.priority, .high)
        XCTAssertFalse(files.first { $0.name == "Info.nfo" }?.wanted ?? true)
    }

    func testChoosingFilesAndPriorityIsSentByIndex() async throws {
        let (service, _) = try await service()
        try await service.setFiles(taskID: "dbid_108", indexes: [0, 1], wanted: false)
        try await service.setFiles(taskID: "dbid_108", indexes: [2], priority: .low)
        let files = try await service.files(taskID: "dbid_108")
        XCTAssertFalse(files[0].wanted)
        XCTAssertFalse(files[1].wanted)
        XCTAssertTrue(files[2].wanted)
        XCTAssertEqual(files[2].priority, .low)
    }

    func testTrackersCanBeAddedAndRemoved() async throws {
        let (service, _) = try await service()
        let before = try await service.trackers(taskID: "dbid_108")
        XCTAssertEqual(before.count, 3)
        XCTAssertEqual(before[1].status, "Connection timed out")
        XCTAssertNil(before[1].seeds, "a failing tracker's -1 counts read as unknown")
        try await service.addTrackers(taskID: "dbid_108", urls: ["udp://new.example.net:6969/announce"])
        try await service.removeTrackers(taskID: "dbid_108", urls: [before[1].url])
        let after = try await service.trackers(taskID: "dbid_108").map(\.url)
        XCTAssertEqual(after, [before[0].url, before[2].url, "udp://new.example.net:6969/announce"])
    }

    func testPeersAndSettings() async throws {
        let (service, _) = try await service()
        let peers = try await service.peers(taskID: "dbid_108")
        XCTAssertEqual(peers.count, 16)
        XCTAssertNotNil(peers.first?.client)
        var settings = try await service.settings(taskID: "dbid_108")
        XCTAssertEqual(settings.maxPeers, 100)
        settings.maxDownloadRate = 5_000
        settings.seedingRatio = 200
        try await service.save(settings, taskID: "dbid_108")
        let saved = try await service.settings(taskID: "dbid_108")
        XCTAssertEqual(saved.maxDownloadRate, 5_000)
        XCTAssertEqual(saved.seedingRatio, 200)
    }

    func testListsReportAPausedTaskAsInactive() async throws {
        let (service, _) = try await service()
        do {
            _ = try await service.files(taskID: "dbid_103")
            XCTFail("a paused task's files aren't listed")
        } catch {
            XCTAssertTrue(TorrentService.isInactive(error))
        }
    }

    func testIdentityComesFromTheMagnetOrTheTorrentFile() async throws {
        let (service, _) = try await service()
        let magnet = try await service.identity(taskID: "dbid_101", uri: "magnet:?xt=urn:btih:ABCDEF0123&dn=x")
        XCTAssertEqual(magnet?.infoHash, "abcdef0123")
        let computed = try await service.identity(taskID: "dbid_108", uri: "Modern Family (2009) Season 1-11.torrent")
        let hash = try XCTUnwrap(computed?.infoHash)
        XCTAssertEqual(hash.count, 40)
        XCTAssertTrue(computed?.magnet.hasPrefix("magnet:?xt=urn:btih:\(hash)") ?? false)
        XCTAssertTrue(computed?.magnet.contains("tracker.opentrackr.org") ?? false, "the magnet carries the trackers")
    }

    func testInfoHashIsTheSHA1OfTheInfoDictionary() throws {
        // d4:infod4:name1:aee → the info dictionary is "d4:name1:ae".
        let torrent = Data("d8:announce14:http://t.x/ann4:infod4:name1:aee".utf8)
        let identity = try XCTUnwrap(TorrentIdentityReader.identity(torrent: torrent))
        let expected = Data("d4:name1:ae".utf8)
        XCTAssertEqual(identity.infoHash, Insecure.SHA1.hash(data: expected).map { String(format: "%02x", $0) }.joined())
        XCTAssertTrue(identity.magnet.contains("dn=a"))
        XCTAssertNil(TorrentIdentityReader.identity(torrent: Data("not bencode".utf8)))
    }

    func testTrackerAddressesArePickedOutOfPastedText() {
        let text = """
        udp://a.example:1337/announce
          https://b.example/announce, http://c.example/ann
        ftp://nope.example/x  not-a-url  udp://a.example:1337/announce
        """
        XCTAssertEqual(TorrentDetailStore.trackerURLs(in: text),
                       ["udp://a.example:1337/announce", "https://b.example/announce", "http://c.example/ann"])
    }
}
