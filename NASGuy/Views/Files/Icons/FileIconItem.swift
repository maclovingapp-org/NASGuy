import AppKit

/// One item of the icon view: its icon or thumbnail over a name of up to two lines.
final class FileIconItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("file-icon")
    private(set) var file: RemoteFile?
    private var thumbnailTask: Task<Void, Never>?
    var cell: FileIconCellView { view as! FileIconCellView }

    override func loadView() { view = FileIconCellView() }

    func show(_ file: RemoteFile, iconSize: CGFloat, location: String?, isCut: Bool, store: FileBrowserStore) {
        let isSameFile = self.file == file
        self.file = file
        cell.iconSize = iconSize
        cell.name = file.name
        cell.location = location
        cell.alphaValue = isCut ? 0.5 : 1
        cell.setAccessibilityLabel(file.name)
        cell.setAccessibilityValue(file.kind)
        guard !isSameFile else { return }
        thumbnailTask?.cancel()
        cell.picture = SystemFileIcon.image(for: file)
        cell.isThumbnail = false
        guard file.hasThumbnail else { return }
        thumbnailTask = Task { [weak self] in
            guard let data = await store.thumbnail(for: file, size: "medium"), !Task.isCancelled, let image = NSImage(data: data) else { return }
            self?.cell.picture = image
            self?.cell.isThumbnail = true
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailTask?.cancel()
        file = nil
        highlightState = .none
    }

    override var isSelected: Bool { didSet { updateHighlight() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateHighlight() } }

    private func updateHighlight() {
        guard isViewLoaded else { return }
        cell.isHighlighted = (isSelected && highlightState != .forDeselection) || highlightState == .forSelection || highlightState == .asDropTarget
        cell.setAccessibilitySelected(isSelected)
    }
}

/// Draws an item. When selected, the icon sits on gray and the name on the accent color.
final class FileIconCellView: NSView {
    let field = NSTextField()
    private let imageView = NSImageView()
    private static let font = NSFont.systemFont(ofSize: 12)
    private static let lineHeight = ceil(font.ascender - font.descender + font.leading) + 1
    private static let padding: CGFloat = 6

    var iconSize: CGFloat = 64 { didSet { if iconSize != oldValue { needsLayout = true; needsDisplay = true } } }
    var name = "" { didSet { if name != oldValue { needsDisplay = true } } }
    var location: String? { didSet { if location != oldValue { needsDisplay = true } } }
    var isHighlighted = false { didSet { if isHighlighted != oldValue { needsDisplay = true } } }
    var picture: NSImage? { didSet { imageView.image = picture } }
    var isThumbnail = false {
        didSet {
            imageView.wantsLayer = true
            imageView.shadow = isThumbnail ? Self.thumbnailShadow : nil
        }
    }
    private static let thumbnailShadow: NSShadow = {
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 1.5
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        return shadow
    }()

    static func size(iconSize: CGFloat, showsLocation: Bool) -> NSSize {
        NSSize(width: max(96, iconSize + 36), height: iconSize + padding * 2 + 4 + lineHeight * 2 + 4 + (showsLocation ? lineHeight : 0))
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.setAccessibilityElement(false)
        imageView.unregisterDraggedTypes()
        addSubview(imageView)
        field.isHidden = true
        field.font = Self.font
        field.alignment = .center
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.focusRingType = .exterior
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.setAccessibilityIdentifier("rename-field")
        addSubview(field)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// The icon, name and margins act as one thing; only the field being edited takes clicks itself.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return !field.isHidden && hit.isDescendant(of: field) ? hit : self
    }

    var iconFrame: NSRect {
        NSRect(x: ((bounds.width - iconSize) / 2).rounded(), y: Self.padding, width: iconSize, height: iconSize)
    }

    /// The part of the cell the name covers.
    var nameFrame: NSRect { nameLayout().frame }

    override func layout() {
        super.layout()
        imageView.frame = iconFrame
        if !field.isHidden { field.frame = NSRect(x: 0, y: iconFrame.maxY + Self.padding + 4, width: bounds.width, height: Self.lineHeight * 2 + 2) }
    }

    func beginEditing() {
        field.stringValue = name
        field.isHidden = false
        field.isEditable = true
        needsLayout = true
        needsDisplay = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(field)
        let base = (name as NSString).deletingPathExtension as NSString
        let hasExtension = (superviewItem?.file?.isDirectory == false) && base.length > 0 && base.length < (name as NSString).length
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: hasExtension ? base.length : (name as NSString).length)
    }

    func endEditing() {
        field.isHidden = true
        needsDisplay = true
    }

    private var superviewItem: FileIconItem? { nextResponder as? FileIconItem }

    // MARK: Drawing

    private func nameLayout() -> (text: NSAttributedString, frame: NSRect) {
        let width = bounds.width - 10
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        var attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .paragraphStyle: style]
        let isEmphasized = isHighlighted && window?.isKeyWindow == true
        attributes[.foregroundColor] = isEmphasized ? NSColor.alternateSelectedControlTextColor : NSColor.labelColor
        let fitted = NameFitter.fit(name, width: width, height: Self.lineHeight * 2 + 2, attributes: attributes)
        let size = fitted.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        let top = iconFrame.maxY + Self.padding + 4
        let wide = min(ceil(size.width), width)
        return (fitted, NSRect(x: ((bounds.width - wide) / 2).rounded(), y: top, width: wide, height: ceil(size.height)))
    }

    override func draw(_ dirtyRect: NSRect) {
        let isKey = window?.isKeyWindow == true
        if isHighlighted {
            NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: iconFrame.insetBy(dx: -Self.padding, dy: -Self.padding), xRadius: 8, yRadius: 8).fill()
        }
        let (text, frame) = nameLayout()
        if field.isHidden {
            if isHighlighted {
                (isKey ? NSColor.selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor).setFill()
                NSBezierPath(roundedRect: frame.insetBy(dx: -4, dy: -1), xRadius: 4, yRadius: 4).fill()
            }
            text.draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        if let location {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingMiddle
            NSAttributedString(string: location, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style])
                .draw(with: NSRect(x: 2, y: frame.maxY + 2, width: bounds.width - 4, height: Self.lineHeight), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
}

/// Shortens a name in the middle, keeping its ending, until it fits its lines.
enum NameFitter {
    static func fit(_ name: String, width: CGFloat, height: CGFloat, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        func fits(_ text: String) -> NSAttributedString? {
            let string = NSAttributedString(string: text, attributes: attributes)
            let size = string.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
            return size.height <= height ? string : nil
        }
        if let whole = fits(name) { return whole }
        let characters = Array(name)
        var low = 2, high = characters.count - 1
        var best = NSAttributedString(string: "…", attributes: attributes)
        while low <= high {
            let kept = (low + high) / 2
            let tail = min(kept / 2, 10)
            if let text = fits(String(characters.prefix(kept - tail)) + "…" + String(characters.suffix(tail))) { best = text; low = kept + 1 } else { high = kept - 1 }
        }
        return best
    }
}
