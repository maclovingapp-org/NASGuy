import AppKit

/// The list view's columns. Which ones show, their order and widths are up to
/// the user and remembered.
enum FileColumn: String, CaseIterable {
    case name, modified, size, kind, created, owner, permissions, location

    var identifier: NSUserInterfaceItemIdentifier { .init(rawValue) }

    var title: String {
        switch self {
        case .name: "Name"
        case .modified: "Date Modified"
        case .size: "Size"
        case .kind: "Kind"
        case .created: "Date Created"
        case .owner: "Owner"
        case .permissions: "Permissions"
        case .location: "Where"
        }
    }

    var width: (minimum: CGFloat, ideal: CGFloat) {
        switch self {
        case .name: (160, 200)
        case .modified, .created: (90, 170)
        case .size: (60, 70)
        case .kind: (70, 104)
        case .owner: (60, 100)
        case .permissions: (80, 100)
        case .location: (100, 200)
        }
    }

    /// The order the NAS can list in, for columns that sort.
    var sortField: FileSortField? {
        switch self {
        case .name: .name
        case .modified: .modified
        case .size: .size
        case .kind: .kind
        case .created: .created
        case .owner: .owner
        case .permissions, .location: nil
        }
    }

    var isHiddenByDefault: Bool { [.created, .owner, .permissions, .location].contains(self) }

    /// `width` drops the time from dates that wouldn't fit, as Finder does.
    func text(for file: RemoteFile, width: CGFloat = .infinity) -> String {
        switch self {
        case .name: file.name
        case .modified: Self.date(file.modified, width: width)
        case .created: Self.date(file.created, width: width)
        case .size: file.isDirectory ? "--" : Format.bytes(file.size)
        case .kind: file.kind
        case .owner: file.owner ?? "--"
        case .permissions: file.permissionString ?? "--"
        case .location: file.parentPath
        }
    }

    static let fullDateWidth: CGFloat = 168

    private static func date(_ date: Date?, width: CGFloat) -> String {
        date.map { $0.formatted(date: .abbreviated, time: width < fullDateWidth ? .omitted : .shortened) } ?? "--"
    }
}
