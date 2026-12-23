import AppKit

/// A label that reports when its text starts being edited.
final class RenameField: NSTextField {
    var onBeginEditing: ((NSTextField) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, isEditable { onBeginEditing?(self) }
        return accepted
    }
}

/// A plain column: secondary text, white on a selected row.
class FileTextCellView: NSTableCellView {
    let label = RenameField(labelWithString: "")
    var textColor: NSColor { NSColor(Instrument.ink2) }

    init(column: FileColumn) {
        super.init(frame: .zero)
        identifier = column.identifier
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        if [.size, .modified, .created].contains(column) {
            label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        label.alignment = column == .size ? .right : .left
        label.lineBreakMode = column == .location ? .byTruncatingMiddle : .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label
        layOut()
        updateColor()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func layOut() {
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { updateColor() } }

    private func updateColor() {
        label.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : textColor
    }
}

/// The name column: the file's icon and its name, which can be edited in place.
final class FileNameCellView: FileTextCellView {
    let icon = NSImageView()
    private lazy var fillsColumn = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
    private lazy var hugsName = label.widthAnchor.constraint(equalToConstant: 0)
    override var textColor: NSColor { .labelColor }

    init() {
        super.init(column: .name)
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.isScrollable = true
        label.cell?.usesSingleLineMode = true
        label.focusRingType = .exterior
        label.setAccessibilityIdentifier("rename-field")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layOut() {
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        addSubview(icon)
        imageView = icon
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            fillsColumn,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    /// While a name is edited its box is only as wide as the name, growing as it's typed.
    func fitEditor(_ text: String?) {
        fillsColumn.isActive = text == nil
        hugsName.isActive = text != nil
        guard let text else { return }
        let width = (text as NSString).size(withAttributes: [.font: label.font ?? .systemFont(ofSize: NSFont.systemFontSize)]).width
        hugsName.constant = min(max(ceil(width) + 14, 40), max(40, bounds.width - label.frame.minX - 2))
    }

    /// The icon and the visible part of the name.
    var contentRect: NSRect {
        var rect = label.frame.union(icon.frame)
        rect.size.width = label.frame.minX - icon.frame.minX + min(label.frame.width, label.intrinsicContentSize.width)
        return rect.insetBy(dx: -2, dy: -4)
    }
}
