import Foundation

/// Finder's type-to-select: typing a name's first letters selects the first
/// item that starts with them ("h" jumps to the first H, "hom" to "home").
/// Keys typed within a second build one search; a pause starts a new one.
/// When nothing starts with the text, the first name that sorts after it is
/// chosen, so typing still lands near the right place.
struct TypeSelectBuffer {
    static let timeout: TimeInterval = 1.0

    private(set) var text = ""
    private var lastKey: Date = .distantPast

    /// Adds a typed character and returns the search text.
    mutating func append(_ character: String, at date: Date = .now) -> String {
        if date.timeIntervalSince(lastKey) > Self.timeout { text = "" }
        lastKey = date
        text += character
        return text
    }

    /// Whether a key press should go to type-select. A space only counts in the
    /// middle of a search, so on its own it still opens Quick Look.
    func accepts(_ character: String, at date: Date = .now) -> Bool {
        guard character.count == 1, let scalar = character.unicodeScalars.first else { return false }
        if CharacterSet.controlCharacters.contains(scalar) || (0xF700...0xF8FF).contains(scalar.value) { return false }
        if character == " " { return !text.isEmpty && date.timeIntervalSince(lastKey) <= Self.timeout }
        return !CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    /// The item to select for `text` among names in display order.
    static func match<ID>(_ text: String, in items: [(id: ID, name: String)]) -> ID? {
        guard !text.isEmpty else { return nil }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        if let hit = items.first(where: { $0.name.range(of: text, options: options.union(.anchored)) != nil }) {
            return hit.id
        }
        // No prefix match: the first name that sorts after the text, as Finder does.
        let after = items.filter { $0.name.localizedStandardCompare(text) == .orderedDescending }
        return after.min { $0.name.localizedStandardCompare($1.name) == .orderedAscending }?.id ?? items.last?.id
    }
}
