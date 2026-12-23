import XCTest
@testable import NASGuy

/// Type-to-select in Files and the speed meters' needle.
final class BrowsingTests: XCTestCase {
    private let names: [(id: Int, name: String)] = [
        (0, "Development"), (1, "Downloads"), (2, "home"), (3, "homes"), (4, "Media"), (5, "PlexMediaServer"), (6, "usbshare1-1"),
    ]

    func testTypeSelectJumpsToFirstNameWithThePrefix() {
        XCTAssertEqual(TypeSelectBuffer.match("h", in: names), 2)
        XCTAssertEqual(TypeSelectBuffer.match("HOMES", in: names), 3)
        XCTAssertEqual(TypeSelectBuffer.match("do", in: names), 1)
    }

    func testTypeSelectWithoutAPrefixMatchLandsOnTheNextName() {
        XCTAssertEqual(TypeSelectBuffer.match("n", in: names), 5, "after Media comes PlexMediaServer")
        XCTAssertEqual(TypeSelectBuffer.match("zzz", in: names), 6, "past the end stays on the last item")
    }

    func testTypeSelectBufferBuildsWithinASecondAndResetsAfter() {
        var buffer = TypeSelectBuffer()
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(buffer.append("h", at: start), "h")
        XCTAssertEqual(buffer.append("o", at: start.addingTimeInterval(0.4)), "ho")
        XCTAssertTrue(buffer.accepts(" ", at: start.addingTimeInterval(0.6)), "a space continues a search")
        XCTAssertEqual(buffer.append("m", at: start.addingTimeInterval(2)), "m", "a pause starts a new search")
        XCTAssertFalse(TypeSelectBuffer().accepts(" "), "a space on its own is left for Quick Look")
        XCTAssertFalse(buffer.accepts("\u{F700}"), "arrow keys are not typing")
    }

    func testSettingsSearchFindsByNamePageAndOtherWords() {
        XCTAssertEqual(SettingsItem.matching("byte"), [.byteUnits])
        XCTAssertEqual(SettingsItem.matching("2fa"), [.trustedDevice])
        XCTAssertEqual(SettingsItem.matching("transfer").first, .simultaneousTransfers, "matches in the name come first")
        XCTAssertTrue(SettingsItem.matching("privacy").allSatisfy { $0.category == .privacy })
        XCTAssertEqual(SettingsItem.matching("pin certificate"), [.certificate], "every word has to match")
        XCTAssertTrue(SettingsItem.matching("  ").isEmpty)
        XCTAssertTrue(SettingsItem.matching("wallpaper").isEmpty)
    }

    func testSizesAndSpeedsUseOneSpellingOfKB() {
        let style = Format.byteStyle
        defer { Format.byteStyle = style }
        Format.byteStyle = .decimal
        for value: Int64 in [0, 512, 1_500, 48_000, 999_000] { XCTAssertFalse(Format.bytes(value).contains("kB"), Format.bytes(value)) }
        XCTAssertTrue(Format.rate(0).hasSuffix("KB/s"))
        XCTAssertTrue(Format.rate(123_000).hasSuffix("KB/s"))
    }

    func testShortDatesDropTheYearOnlyThisYear() {
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19))!
        let thisYear = calendar.date(from: DateComponents(year: 2026, month: 8, day: 29, hour: 16, minute: 10))!
        let lastYear = calendar.date(from: DateComponents(year: 2025, month: 8, day: 29))!
        XCTAssertFalse(Format.shortDate(thisYear, now: now).contains("2026"))
        XCTAssertTrue(Format.shortDate(lastYear, now: now).contains("2025"))
        XCTAssertEqual(Format.shortDate(nil), "—")
    }
}
