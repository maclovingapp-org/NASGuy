import XCTest
@testable import NASGuy

/// What Files does like Finder, through the real store and the fixture NAS.
@MainActor
final class FinderFeatureTests: XCTestCase {
    /// Stores refer to the app weakly, so the test keeps it.
    private var app: AppStore?

    override func tearDown() async throws {
        app = nil
    }

    private func waitFor(_ timeout: TimeInterval = 10, _ condition: @MainActor @escaping () -> Bool) async -> Bool {
        await waitUntil(timeout: timeout) { await MainActor.run { condition() } }
    }

    private func filesAtDocuments() async throws -> FileBrowserStore {
        let app = AppStore(environment: .fixture(mode: .standard, overrides: DebugOverrides()))
        self.app = app
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let store = try XCTUnwrap(app.files)
        store.start()
        store.navigate(to: "/Documents")
        let loaded = await waitFor { store.currentPath == "/Documents" && !store.items.isEmpty }
        XCTAssertTrue(loaded)
        return store
    }

    private func select(_ name: String, in store: FileBrowserStore) throws {
        store.selection = [try XCTUnwrap(store.items.first { $0.name == name }, name).id]
    }

    func testInverseMovesGoBackToEachOriginalFolder() {
        let move = FileMove(paths: ["/a/one", "/b/two", "/a/three"], destination: "/c")
        XCTAssertEqual(move.inverse, [FileMove(paths: ["/c/one", "/c/three"], destination: "/a"),
                                      FileMove(paths: ["/c/two"], destination: "/b")])
    }

    func testCopyNamesMatchFinder() {
        XCTAssertEqual(FileBrowserStore.copyName(for: "Plan.pdf", isDirectory: false, taken: []), "Plan copy.pdf")
        XCTAssertEqual(FileBrowserStore.copyName(for: "Plan.pdf", isDirectory: false, taken: ["plan copy.pdf"]), "Plan copy 2.pdf")
        XCTAssertEqual(FileBrowserStore.copyName(for: "v1.2", isDirectory: true, taken: []), "v1.2 copy")
        XCTAssertEqual(FileBrowserStore.copyName(for: "README", isDirectory: false, taken: ["readme copy", "readme copy 2"]), "README copy 3")
    }

    func testDuplicateAddsACopyAndLeavesNothingBehind() async throws {
        let store = try await filesAtDocuments()
        let before = store.items.count
        try select("Budget 2026.xlsx", in: store)
        store.duplicateSelection()
        let made = await waitFor { store.items.contains { $0.name == "Budget 2026 copy.xlsx" } }
        XCTAssertTrue(made)
        let clean = await waitFor { !store.items.contains { $0.name.hasPrefix(".nasguy-duplicate") } && store.items.count == before + 1 }
        XCTAssertTrue(clean, "\(store.items.map(\.name))")
    }

    func testDroppingOnAFolderMovesAndUndoMovesBack() async throws {
        let store = try await filesAtDocuments()
        let undo = UndoManager()
        store.undoManager = undo
        let path = "/Documents/Budget 2026.xlsx"
        XCTAssertTrue(store.canDrop([path], into: "/Documents/Contracts", copy: false))
        XCTAssertFalse(store.canDrop([path], into: "/Documents", copy: false), "already there")
        XCTAssertFalse(store.canDrop(["/Documents/Contracts"], into: "/Documents/Contracts", copy: false), "a folder can't go into itself")
        store.dropItems(paths: [path], into: "/Documents/Contracts", copy: false)
        let moved = await waitFor { !store.items.contains { $0.path == path } }
        XCTAssertTrue(moved)
        let canUndo = await waitFor { undo.canUndo }
        XCTAssertTrue(canUndo)
        undo.undo()
        let back = await waitFor { store.items.contains { $0.path == path } }
        XCTAssertTrue(back)
        XCTAssertTrue(undo.canRedo)
    }

    func testDroppingWithOptionCopies() async throws {
        let store = try await filesAtDocuments()
        store.dropItems(paths: ["/Documents/Budget 2026.xlsx"], into: "/Documents/Contracts", copy: true)
        store.expand("/Documents/Contracts")
        let copied = await waitFor {
            store.refresh()
            return store.childItems["/Documents/Contracts"]?.contains { $0.name == "Budget 2026.xlsx" } == true
        }
        XCTAssertTrue(copied)
        XCTAssertTrue(store.items.contains { $0.name == "Budget 2026.xlsx" })
    }

    func testCompressThenExtract() async throws {
        let store = try await filesAtDocuments()
        try select("Meeting notes.md", in: store)
        XCTAssertTrue(store.canCompress)
        XCTAssertFalse(store.canExtract, "not an archive")
        store.compressSelection()
        let zipped = await waitFor { store.items.contains { $0.name == "Meeting notes.zip" } }
        XCTAssertTrue(zipped)
        try select("Meeting notes.zip", in: store)
        XCTAssertTrue(store.canExtract)
        store.extractSelection()
        let unzipped = await waitFor { store.items.contains { $0.name == "Meeting notes" && $0.isDirectory } }
        XCTAssertTrue(unzipped, "\(store.items.map(\.name))")
    }

    func testFolderSizeAndExpandingInPlace() async throws {
        let store = try await filesAtDocuments()
        await store.measureFolder("/Documents/Contracts")
        XCTAssertNotNil(store.folderSizes["/Documents/Contracts"])
        store.expand("/Documents/Contracts")
        let expanded = await waitFor { store.childItems["/Documents/Contracts"] != nil }
        XCTAssertTrue(expanded)
        store.collapse("/Documents/Contracts")
        XCTAssertFalse(store.expandedPaths.contains("/Documents/Contracts"))
    }

    func testNewFolderWithSelection() async throws {
        let store = try await filesAtDocuments()
        try select("Meeting notes.md", in: store)
        store.newFolderWithSelection()
        let done = await waitFor {
            store.items.contains { $0.name == "New Folder With Items" } && !store.items.contains { $0.name == "Meeting notes.md" }
        }
        XCTAssertTrue(done)
    }

    func testGoToFolderAndFavorites() async throws {
        let store = try await filesAtDocuments()
        let opened = await store.goTo(path: "Contracts/")
        XCTAssertNil(opened)
        XCTAssertEqual(store.currentPath, "/Documents/Contracts")
        let missing = await store.goTo(path: "/Documents/Nowhere")
        XCTAssertNotNil(missing)
        XCTAssertEqual(store.currentPath, "/Documents/Contracts", "a wrong path goes nowhere")
        store.favorites = []
        store.addFavorites(["/Documents", "/Documents", "/"])
        XCTAssertEqual(store.favorites, ["/Documents"])
        store.removeFavorite("/Documents")
        XCTAssertTrue(store.favorites.isEmpty)
    }

    func testAppearanceSetting() {
        XCTAssertFalse(SettingsItem.matching("dark").isEmpty, "Appearance is found by searching for dark")
        XCTAssertNil(AppearanceMode.system.nsAppearance)
        XCTAssertEqual(AppearanceMode.dark.nsAppearance?.name, .darkAqua)
    }
}
