import Foundation

/// How a folder's contents are laid out, like Finder's list and icon views.
enum FilesViewMode: String, CaseIterable, Identifiable {
    case list
    case grid

    var id: String { rawValue }
}

extension FileSortField {
    var menuTitle: String {
        switch self {
        case .name: "Name"
        case .size: "Size"
        case .kind: "Kind"
        case .modified: "Date Modified"
        case .created: "Date Created"
        case .owner: "Owner"
        }
    }

    static let menuChoices: [FileSortField] = [.name, .kind, .modified, .created, .size, .owner]
}
