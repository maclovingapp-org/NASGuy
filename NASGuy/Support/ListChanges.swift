import Foundation

/// Which rows of a list went and came between two versions of it.
///
/// Swift's own `difference(from:)` takes time and memory that grow with the square of the number of
/// changes: refreshing a long folder from thousands of loaded rows to its first page froze the app. Lists
/// only animate small changes, so this gives up as soon as there are too many to show that way.
struct ListChanges: Equatable {
    var removed = IndexSet()
    var inserted = IndexSet()

    var isEmpty: Bool { removed.isEmpty && inserted.isEmpty }
    var count: Int { removed.count + inserted.count }

    /// The changes from `old` to `new`, or nil when there are more than `limit`.
    static func between<Key: Hashable>(_ old: [Key], _ new: [Key], limit: Int = 200) -> ListChanges? {
        guard abs(old.count - new.count) <= limit else { return nil }
        var start = 0
        while start < old.count, start < new.count, old[start] == new[start] { start += 1 }
        var oldEnd = old.count, newEnd = new.count
        while oldEnd > start, newEnd > start, old[oldEnd - 1] == new[newEnd - 1] { oldEnd -= 1; newEnd -= 1 }

        // Anything only in one of the two has to go or come; counting those is quick.
        let before = Set(old[start..<oldEnd]), after = Set(new[start..<newEnd])
        guard before.subtracting(after).count + after.subtracting(before).count <= limit else { return nil }

        var changes = ListChanges()
        for (offset, key) in old[start..<oldEnd].enumerated() where !after.contains(key) { changes.removed.insert(start + offset) }
        for (offset, key) in new[start..<newEnd].enumerated() where !before.contains(key) { changes.inserted.insert(start + offset) }
        let keptBefore = old[start..<oldEnd].filter(after.contains), keptAfter = new[start..<newEnd].filter(before.contains)
        if keptBefore == keptAfter { return changes }

        // Some rows also moved. A long stretch in another order isn't worth comparing row by row.
        guard keptBefore.count + keptAfter.count <= 1_000 else { return nil }
        changes = ListChanges()
        for change in Array(new[start..<newEnd]).difference(from: Array(old[start..<oldEnd])) {
            switch change {
            case .remove(let offset, _, _): changes.removed.insert(start + offset)
            case .insert(let offset, _, _): changes.inserted.insert(start + offset)
            }
        }
        return changes.count <= limit ? changes : nil
    }
}
