import XCTest
@testable import NASGuy

/// The sample NAS has to agree with itself: it's what screenshots show.
final class FixtureConsistencyTests: XCTestCase {
    func testFoldersAndVolumeReportTheSameFreeSpace() async throws {
        for mode in [FixtureMode.standard, .warnings] {
            let connection = try await FixtureConnection.make(mode: mode)
            let storage = try await connection.system.storage()
            let volume = try XCTUnwrap(storage.volumes.first)
            let free = try XCTUnwrap(volume.totalBytes) - XCTUnwrap(volume.usedBytes)
            let shares = try await connection.files.listShares(offset: 0, limit: 50, sort: FileSort()).items
            XCTAssertFalse(shares.isEmpty)
            XCTAssertTrue(shares.allSatisfy { $0.freeBytes == free }, "\(mode)")
        }
    }
}
