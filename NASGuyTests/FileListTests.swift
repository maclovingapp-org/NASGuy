import XCTest
@testable import NASGuy

/// The list view's own behaviour, in a window that's never shown. Drags use a
/// private pasteboard, so the clipboard isn't touched.
@MainActor
final class FileListTests: XCTestCase {
    private var app: AppStore?
    private var window: NSWindow?

    override func tearDown() async throws {
        window = nil
        app = nil
    }

    private func waitFor(_ condition: @MainActor @escaping () -> Bool) async -> Bool {
        await waitUntil(timeout: 10) { await MainActor.run { condition() } }
    }

    private func makeList() async throws -> (FileBrowserStore, FileListController) {
        let app = AppStore(environment: .fixture(mode: .standard, overrides: DebugOverrides()))
        self.app = app
        app.start()
        _ = await waitFor { app.linkState == .connected }
        let store = try XCTUnwrap(app.files)
        store.start()
        store.navigate(to: "/Documents")
        _ = await waitFor { store.currentPath == "/Documents" && !store.items.isEmpty }
        let list = FileListController(store: store)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        scroll.documentView = list.outline
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        self.window = window
        list.update(items: store.items, isSearch: false)
        return (store, list)
    }

    private func row(_ name: String, in list: FileListController) throws -> Int {
        try XCTUnwrap((0..<list.outline.numberOfRows).first { list.outline.node(atRow: $0)?.file.name == name }, name)
    }

    func testSelectingSeveralRowsReachesTheStoreAndBack() async throws {
        let (store, list) = try await makeList()
        XCTAssertEqual(list.outline.numberOfRows, store.items.count)
        XCTAssertTrue(list.outline.allowsMultipleSelection)
        list.outline.selectRowIndexes([0, 2], byExtendingSelection: false)
        list.outline.selectRowIndexes([4], byExtendingSelection: true)
        XCTAssertEqual(store.selection, Set([0, 2, 4].map { store.items[$0].id }))
        store.selection = [store.items[1].id]
        list.update(items: store.items, isSearch: false)
        XCTAssertEqual(list.outline.selectedRowIndexes, [1])
    }

    func testDraggingSeveralItemsOntoAFolderMovesThem() async throws {
        let (store, list) = try await makeList()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let names = ["Budget 2026.xlsx", "Meeting notes.md"]
        let writers = try names.map { name in
            try XCTUnwrap(list.outlineView(list.outline, pasteboardWriterForItem: try XCTUnwrap(list.outline.node(atRow: try row(name, in: list)))))
        }
        board.clearContents()
        XCTAssertTrue(board.writeObjects(writers))
        XCTAssertEqual(board.remoteItems.map(\.name), names)

        let folder = try XCTUnwrap(list.outline.node(atRow: try row("Contracts", in: list)))
        let drag = FakeDrag(board, mask: [.move, .copy])
        XCTAssertEqual(list.outlineView(list.outline, validateDrop: drag, proposedItem: folder, proposedChildIndex: -1), .move)
        XCTAssertEqual(list.outlineView(list.outline, validateDrop: drag, proposedItem: nil, proposedChildIndex: 0), [], "they're already in this folder")
        XCTAssertEqual(list.outlineView(list.outline, validateDrop: FakeDrag(board, mask: .copy), proposedItem: folder, proposedChildIndex: -1), .copy,
                       "Option copies")
        XCTAssertTrue(list.outlineView(list.outline, acceptDrop: drag, item: folder, childIndex: -1))
        let moved = await waitFor { !store.items.contains { names.contains($0.name) } }
        XCTAssertTrue(moved)
    }

    func testDroppingFinderFilesUploads() async throws {
        let (_, list) = try await makeList()
        let file = temporaryDirectory().appending(path: "From Finder.txt")
        try Data("hello".utf8).write(to: file)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([file as NSURL])
        XCTAssertEqual(list.outlineView(list.outline, validateDrop: FakeDrag(board, mask: .copy), proposedItem: nil, proposedChildIndex: 0), .copy)
    }

    func testRenamingInPlaceSelectsTheNameWithoutItsExtension() async throws {
        let (store, list) = try await makeList()
        let window = try XCTUnwrap(window)
        store.selection = ["/Documents/Budget 2026.xlsx"]
        store.beginRename()
        list.update(items: store.items, isSearch: false)
        let editing = await waitFor { window.firstResponder is NSTextView }
        XCTAssertTrue(editing)
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual((editor.string as NSString).substring(with: editor.selectedRange()), "Budget 2026")
        editor.insertText("Budget 2027", replacementRange: editor.selectedRange())
        window.makeFirstResponder(list.outline)
        let renamed = await waitFor { store.items.contains { $0.name == "Budget 2027.xlsx" } }
        XCTAssertTrue(renamed)
        XCTAssertNil(store.renamingID)
    }

    func testTypingJumpsByName() async throws {
        let (_, list) = try await makeList()
        let name = list.outline.tableColumn(withIdentifier: FileColumn.name.identifier)
        let node = try XCTUnwrap(list.outline.node(atRow: 1))
        XCTAssertEqual(list.outlineView(list.outline, typeSelectStringFor: name, item: node), node.file.name)
    }

    func testDatesDropTheTimeInNarrowColumns() throws {
        var file = try XCTUnwrap(FixtureFile.sample)
        file.modified = Date(timeIntervalSince1970: 1_780_000_000)
        XCTAssertGreaterThan(FileColumn.modified.text(for: file).count, FileColumn.modified.text(for: file, width: 100).count)
    }
}

private enum FixtureFile {
    static var sample: RemoteFile? {
        let json = #"{"path":"/a/b.txt","name":"b.txt","isdir":false}"#
        return (try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))).flatMap { FileStationService.file(from: $0, isShare: false) }
    }
}

/// Stands in for a drag over the list.
@MainActor
final class FakeDrag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSourceOperationMask: NSDragOperation

    init(_ pasteboard: NSPasteboard, mask: NSDragOperation) {
        draggingPasteboard = pasteboard
        draggingSourceOperationMask = mask
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
