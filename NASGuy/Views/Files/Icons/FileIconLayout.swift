import AppKit

/// A uniform grid, filled from the leading edge like Finder's icon view. Only
/// the cells on screen are worked out, so long folders scroll smoothly.
final class FileIconLayout: NSCollectionViewLayout {
    static let inset = NSEdgeInsets(top: 12, left: 16, bottom: 16, right: 16)
    private static let gap = NSSize(width: 8, height: 10)

    var cellSize = NSSize(width: 112, height: 120) {
        didSet { if cellSize != oldValue { invalidateLayout() } }
    }
    private(set) var columns = 1
    private var step = NSSize.zero
    private var count = 0

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        count = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
        let width = max(0, collectionView.bounds.width - Self.inset.left - Self.inset.right)
        columns = max(1, Int((width + Self.gap.width) / (cellSize.width + Self.gap.width)))
        // Spare width goes between the columns.
        let spare = columns > 1 ? max(0, (width - CGFloat(columns) * cellSize.width) / CGFloat(columns - 1)) : 0
        step = NSSize(width: (cellSize.width + spare).rounded(.down), height: cellSize.height + Self.gap.height)
    }

    override var collectionViewContentSize: NSSize {
        let rows = (count + columns - 1) / columns
        let height = Self.inset.top + CGFloat(rows) * step.height - (rows > 0 ? Self.gap.height : 0) + Self.inset.bottom
        return NSSize(width: collectionView?.bounds.width ?? 0, height: height)
    }

    func frame(at index: Int) -> NSRect {
        NSRect(origin: NSPoint(x: Self.inset.left + CGFloat(index % columns) * step.width, y: Self.inset.top + CGFloat(index / columns) * step.height), size: cellSize)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = frame(at: indexPath.item)
        return attributes
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard count > 0, step.height > 0 else { return [] }
        let first = max(0, Int((rect.minY - Self.inset.top) / step.height)) * columns
        let last = min(count, (Int(max(0, rect.maxY - Self.inset.top) / step.height) + 1) * columns)
        guard first < last else { return [] }
        return (first..<last).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }.filter { $0.frame.intersects(rect) }
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool { newBounds.width != collectionView?.bounds.width }
}
