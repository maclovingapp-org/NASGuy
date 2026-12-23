import XCTest
@testable import NASGuy

/// What makes the file views feel like Finder: changes show at once, come back
/// if the NAS refuses, and files open in their apps.
@MainActor
final class FinderFeelTests: XCTestCase {
    private var app: AppStore?
    private var window: NSWindow?
    private var icons: FileIconController?

    override func tearDown() async throws {
        icons?.stop()
        icons = nil
        window = nil
        app = nil
    }

    private func waitFor(_ condition: @MainActor @escaping () -> Bool) async -> Bool {
        await waitUntil(timeout: 10) { await MainActor.run { condition() } }
    }

    private func makeStore(at path: String = "/Documents") async throws -> FileBrowserStore {
        let app = AppStore(environment: .fixture(mode: .standard, overrides: DebugOverrides()))
        self.app = app
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let store = try XCTUnwrap(app.files)
        store.start()
        store.navigate(to: path)
        let loaded = await waitFor { store.currentPath == path && store.hasLoadedOnce && !store.isLoading }
        XCTAssertTrue(loaded)
        return store
    }

    private func makeIcons(_ store: FileBrowserStore) -> FileIconController {
        let icons = FileIconController(store: store)
        host(icons.collection)
        icons.update(items: store.items, isSearch: false, iconSize: 64)
        icons.collection.layoutSubtreeIfNeeded()
        self.icons = icons
        return icons
    }

    private func host(_ view: NSView) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 620, height: 400))
        scroll.documentView = view
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        self.window = window
        window.layoutIfNeeded()
    }

    // MARK: At once

    func testDeletedItemsLeaveTheListBeforeTheNASIsDone() async throws {
        let store = try await makeStore()
        let count = store.items.count
        let path = "/Documents/Budget 2026.xlsx"
        store.selection = [path]
        store.requestDelete()
        store.confirmDelete(try XCTUnwrap(store.deleteRequest))
        XCTAssertFalse(store.items.contains { $0.path == path }, "gone without waiting")
        XCTAssertEqual(store.itemCountText, "\(count - 1) items")
        let done = await waitFor { store.leaving.isEmpty && !store.isLoading }
        XCTAssertTrue(done)
        XCTAssertFalse(store.items.contains { $0.path == path })
        XCTAssertEqual(store.itemCountText, "\(count - 1) items")
    }

    func testMovedItemsLeaveAtOnceAndArrive() async throws {
        let store = try await makeStore()
        let path = "/Documents/Meeting notes.md"
        store.dropItems(paths: [path], into: "/Documents/Contracts", copy: false)
        XCTAssertFalse(store.items.contains { $0.path == path })
        let done = await waitFor { store.leaving.isEmpty && !store.isLoading }
        XCTAssertTrue(done)
        store.navigate(to: "/Documents/Contracts")
        let arrived = await waitFor { store.items.contains { $0.name == "Meeting notes.md" } }
        XCTAssertTrue(arrived)
    }

    func testARefusedMoveBringsTheItemsBack() async throws {
        let store = try await makeStore()
        let path = "/Documents/Meeting notes.md"
        store.startCopyMove(paths: [path], destination: "/No such share/Folder", move: true, overwrite: nil)
        XCTAssertFalse(store.items.contains { $0.path == path })
        let back = await waitFor { store.items.contains { $0.path == path } }
        XCTAssertTrue(back)
        XCTAssertTrue(store.leaving.isEmpty)
    }

    func testRenamingShowsAtOnceAndARefusedNameIsPutBack() async throws {
        let store = try await makeStore()
        let path = "/Documents/Meeting notes.md"
        store.selection = [path]
        store.rename(path, to: "Notes.md")
        XCTAssertTrue(store.items.contains { $0.name == "Notes.md" })
        XCTAssertEqual(store.selection, ["/Documents/Notes.md"])
        let settled = await waitFor { !store.isLoading && store.items.contains { $0.name == "Notes.md" } }
        XCTAssertTrue(settled)
        store.rename("/Documents/Notes.md", to: "Contracts")
        let back = await waitFor { store.items.contains { $0.name == "Notes.md" } && store.items.filter { $0.name == "Contracts" }.count == 1 }
        XCTAssertTrue(back, "the name is taken")
    }

    func testNewFolderAppearsInOrderReadyToBeNamed() async throws {
        let store = try await makeStore(at: "/Projects")
        store.newFolder()
        let naming = await waitFor { store.renamingID == "/Projects/untitled folder" }
        XCTAssertTrue(naming)
        XCTAssertEqual(store.selection, ["/Projects/untitled folder"])
        let folders = store.items.filter(\.isDirectory).map(\.name)
        XCTAssertEqual(folders, folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        XCTAssertEqual(store.items.map(\.isDirectory), store.items.map(\.isDirectory).sorted { $0 && !$1 }, "folders stay first")
        store.renameText = "Plans 2027"
        store.commitRename()
        XCTAssertTrue(store.items.contains { $0.name == "Plans 2027" })
        let settled = await waitFor { !store.isLoading && store.items.contains { $0.path == "/Projects/Plans 2027" } }
        XCTAssertTrue(settled)
    }

    func testGoingBackSelectsTheFolderYouWereIn() async throws {
        let store = try await makeStore()
        store.open(try XCTUnwrap(store.items.first { $0.name == "Contracts" }))
        XCTAssertEqual(store.currentPath, "/Documents/Contracts")
        store.goBack()
        let selected = await waitFor { store.selection == ["/Documents/Contracts"] }
        XCTAssertTrue(selected)
    }

    // MARK: Opening

    func testDoubleClickedFilesOpenInTheirAppFromALockedCopy() async throws {
        let store = try await makeStore()
        var opened: [URL] = []
        store.opener = { urls, _ in opened += urls }
        let file = try XCTUnwrap(store.items.first { $0.name == "Meeting notes.md" })
        store.open(file)
        _ = await waitFor { opened.count == 1 }
        let url = try XCTUnwrap(opened.first)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.lastPathComponent, "Meeting notes.md")
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: url.path))
        XCTAssertFalse(FileManager.default.isWritableFile(atPath: url.path), "edits wouldn't reach the NAS")
        store.open(file)
        _ = await waitFor { opened.count == 2 }
        XCTAssertEqual(opened.last, url, "the same version isn't fetched twice")
    }

    func testQuickLookFollowsTheSelectionAndCleansUp() async throws {
        let store = try await makeStore()
        store.selection = ["/Documents/Meeting notes.md"]
        store.toggleQuickLook()
        _ = await waitFor { store.quickLookURL != nil }
        let first = try XCTUnwrap(store.quickLookURL)
        XCTAssertEqual(first.lastPathComponent, "Meeting notes.md")
        store.selection = ["/Documents/Contracts"]
        XCTAssertEqual(store.quickLookItem?.name, "Contracts")
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        _ = await waitFor { store.quickLookURL != nil }
        let icon = try XCTUnwrap(store.quickLookURL)
        XCTAssertNotNil(NSImage(contentsOf: icon), "folders show their icon")
        store.toggleQuickLook()
        XCTAssertNil(store.quickLookItem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: icon.path))
    }

    // MARK: Icon view

    func testIconsFillTheWidthAndOnlyVisibleCellsAreLaidOut() async throws {
        let store = try await makeStore()
        let icons = makeIcons(store)
        XCTAssertEqual(icons.collection.numberOfItems(inSection: 0), store.items.count)
        XCTAssertGreaterThan(icons.layout.columns, 2)
        let last = icons.layout.frame(at: icons.layout.columns - 1)
        XCTAssertEqual(last.maxX, icons.collection.bounds.width - FileIconLayout.inset.right, accuracy: CGFloat(icons.layout.columns))
        XCTAssertTrue(icons.layout.layoutAttributesForElements(in: NSRect(x: 0, y: 100_000, width: 600, height: 400)).isEmpty)
    }

    func testArrowKeysMoveAndExtendTheSelection() async throws {
        let store = try await makeStore()
        let icons = makeIcons(store)
        let columns = icons.layout.columns
        icons.move(.rightArrow, extending: false)
        XCTAssertEqual(store.selection, [store.items[0].id])
        icons.move(.rightArrow, extending: false)
        XCTAssertEqual(store.selection, [store.items[1].id])
        icons.move(.rightArrow, extending: true)
        XCTAssertEqual(store.selection, Set(store.items[1...2].map(\.id)))
        icons.move(.leftArrow, extending: true)
        XCTAssertEqual(store.selection, [store.items[1].id], "shrinks back toward where it began")
        icons.move(.upArrow, extending: false)
        XCTAssertEqual(store.selection, [store.items[1].id], "already in the top row")
        icons.move(.downArrow, extending: false)
        XCTAssertEqual(store.selection, [store.items[min(1 + columns, store.items.count - 1)].id])
        XCTAssertTrue(icons.typeSelect("b"))
        XCTAssertEqual(store.selection, ["/Documents/Budget 2026.xlsx"])
    }

    func testRenamingAnIconSelectsTheNameWithoutItsExtension() async throws {
        let store = try await makeStore()
        let icons = makeIcons(store)
        let window = try XCTUnwrap(window)
        store.selection = ["/Documents/Budget 2026.xlsx"]
        store.beginRename()
        icons.update(items: store.items, isSearch: false, iconSize: 64)
        let editing = await waitFor { window.firstResponder is NSTextView }
        XCTAssertTrue(editing)
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual((editor.string as NSString).substring(with: editor.selectedRange()), "Budget 2026")
        editor.insertText("Budget 2027", replacementRange: editor.selectedRange())
        window.makeFirstResponder(icons.collection)
        XCTAssertNil(store.renamingID)
        XCTAssertTrue(store.items.contains { $0.name == "Budget 2027.xlsx" })
    }

    func testIconsFollowChangesInTheFolder() async throws {
        let store = try await makeStore()
        let icons = makeIcons(store)
        let before = store.items.count
        store.dropItems(paths: ["/Documents/Meeting notes.md"], into: "/Documents/Contracts", copy: false)
        icons.update(items: store.items, isSearch: false, iconSize: 64)
        XCTAssertEqual(icons.collection.numberOfItems(inSection: 0), before - 1)
        XCTAssertEqual(icons.items.map(\.id), store.items.map(\.id))
    }

    func testDroppingOnAFolderIconMovesIntoIt() async throws {
        let store = try await makeStore()
        let icons = makeIcons(store)
        let board = NSPasteboard(name: .init("FinderFeelTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let dragged = try XCTUnwrap(store.items.firstIndex { $0.name == "Meeting notes.md" })
        let writer = try XCTUnwrap(icons.collectionView(icons.collection, pasteboardWriterForItemAt: IndexPath(item: dragged, section: 0)))
        board.clearContents()
        board.writeObjects([writer])
        let folder = try XCTUnwrap(store.items.firstIndex { $0.name == "Contracts" })
        let target = IndexPath(item: folder, section: 0)
        var proposed = target as NSIndexPath
        var kind = NSCollectionView.DropOperation.on
        // The fake pointer is at the top left margin, so the proposal stands.
        let drag = FakeDrag(board, mask: [.move, .copy])
        XCTAssertEqual(icons.collectionView(icons.collection, validateDrop: drag, proposedIndexPath: &proposed, dropOperation: &kind), .move)
        XCTAssertEqual(kind, .on)
        XCTAssertTrue(icons.collectionView(icons.collection, acceptDrop: drag, indexPath: target, dropOperation: .on))
        XCTAssertFalse(store.items.contains { $0.name == "Meeting notes.md" })
        let done = await waitFor { store.leaving.isEmpty }
        XCTAssertTrue(done)
    }

    func testAFolderComesBackScrolledWhereItWas() async throws {
        let store = try await makeStore(at: "/Projects/Generated Reports")
        let icons = makeIcons(store)
        icons.collection.scroll(NSPoint(x: 0, y: 260))
        let offset = icons.collection.visibleRect.minY
        XCTAssertGreaterThan(offset, 100)
        store.navigate(to: "/Documents")
        _ = await waitFor { store.currentPath == "/Documents" && !store.isLoading && !store.items.isEmpty }
        icons.update(items: store.items, isSearch: false, iconSize: 64)
        window?.layoutIfNeeded()
        XCTAssertLessThan(icons.collection.visibleRect.minY, 1, "a new folder starts at the top")
        XCTAssertEqual(icons.layout.layoutAttributesForElements(in: NSRect(x: 0, y: 0, width: 620, height: 10_000)).count, store.items.count)
        // Screen updates between folders lay out whatever is there.
        try await Task.sleep(for: .milliseconds(150))
        store.navigate(to: "/Projects/Generated Reports")
        _ = await waitFor { !store.isLoading && store.items.count > 20 }
        icons.update(items: store.items, isSearch: false, iconSize: 64)
        XCTAssertEqual(icons.collection.visibleRect.minY, offset, accuracy: 1)
    }

    func testClosingTheIconViewLeavesNothingToLayOut() async throws {
        let store = try await makeStore(at: "/Projects/Generated Reports")
        weak var released: FileIconController?
        let collection = makeIcons(store).collection
        released = icons
        // Switching to the list while the icons are scrolled and need a layout.
        collection.scroll(NSPoint(x: 0, y: 2000))
        collection.needsLayout = true
        icons?.stop()
        icons = nil
        XCTAssertNil(collection.window)
        window?.layoutIfNeeded()
        window?.displayIfNeeded()
        let isFreed = await waitFor { released == nil }
        XCTAssertTrue(isFreed, "nothing keeps a closed icon view")
        window?.layoutIfNeeded()
    }

    func testLongNamesKeepTheirEnding() {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12)]
        let name = String(repeating: "Quarterly report ", count: 12) + "final.pdf"
        let fitted = NameFitter.fit(name, width: 100, height: 34, attributes: attributes).string
        XCTAssertTrue(fitted.hasSuffix("final.pdf"))
        XCTAssertTrue(fitted.contains("…"))
        XCTAssertEqual(NameFitter.fit("Plan.pdf", width: 100, height: 34, attributes: attributes).string, "Plan.pdf")
    }

    // MARK: List view

    func testTheListChangesInPlace() async throws {
        let store = try await makeStore()
        let list = FileListController(store: store)
        host(list.outline)
        list.update(items: store.items, isSearch: false)
        let kept = try XCTUnwrap(list.outline.node(atRow: 0))
        store.dropItems(paths: ["/Documents/Meeting notes.md"], into: "/Documents/Contracts", copy: false)
        list.update(items: store.items, isSearch: false)
        XCTAssertEqual(list.outline.numberOfRows, store.items.count)
        XCTAssertTrue(list.outline.node(atRow: 0) === kept)
        XCTAssertEqual((0..<list.outline.numberOfRows).map { list.outline.node(atRow: $0)?.file.id }, store.items.map(\.id))

        // A folder opened in place gets its rows once they're here.
        store.expand("/Documents/Contracts")
        list.update(items: store.items, isSearch: false)
        _ = await waitFor { store.childItems["/Documents/Contracts"]?.isEmpty == false }
        list.update(items: store.items, isSearch: false)
        XCTAssertEqual(list.outline.numberOfRows, store.listedItems.count)
        XCTAssertEqual((0..<list.outline.numberOfRows).map { list.outline.node(atRow: $0)?.file.id }, store.listedItems.map(\.id))
    }

    func testKeysMatchFinder() async throws {
        let store = try await makeStore()
        func press(_ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            store.handleKey(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                                           characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0)))
        }
        store.selection = ["/Documents/Contracts"]
        XCTAssertTrue(try press("\r"))
        XCTAssertEqual(store.renamingID, "/Documents/Contracts")
        store.cancelRename()
        XCTAssertTrue(try press("\u{F701}", .command))
        XCTAssertEqual(store.currentPath, "/Documents/Contracts")
        XCTAssertTrue(try press("\u{F700}", .command))
        XCTAssertEqual(store.currentPath, "/Documents")
        XCTAssertFalse(try press("a"))
    }
}
