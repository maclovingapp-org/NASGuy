import Foundation

/// One row of the list view. `NSOutlineView` tells rows apart by object, so a
/// path keeps its node while the list refreshes around it.
final class FileNode: NSObject {
    var file: RemoteFile
    var children: [FileNode] = []

    init(file: RemoteFile) { self.file = file }
}
