import Foundation

/// A dynamically typed JSON value used for tolerant decoding of Synology wire
/// responses.
///
/// DSM responses vary between DSM releases, package versions, and models:
/// numbers arrive as strings, booleans arrive as `0`/`1` or `"yes"`, optional
/// fields go missing or become `null`, and new fields appear. Wire payloads are
/// therefore parsed into `JSONValue` first and then mapped into strict domain
/// models with the lenient accessors below. Nothing here throws for type
/// variance; mapping code decides which fields are required.
enum JSONValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    static func parse(_ data: Data) throws -> JSONValue {
        // `JSONSerialization` rather than `JSONDecoder`: finding out a value's type by trying each one in turn
        // made reading a long folder listing slow.
        guard let root = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else {
            throw DSMError.malformedResponse("The NAS returned data NAS Guy could not read.")
        }
        return JSONValue(root)
    }

    private init(_ value: Any) {
        switch value {
        case let text as String: self = .string(text)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if !CFNumberIsFloatType(number), let whole = Int64(exactly: number) {
                self = .int(whole)
            } else {
                // `1.0` counts as a whole number, as it always has here.
                self = Int64(exactly: number.doubleValue).map(JSONValue.int) ?? .double(number.doubleValue)
            }
        case let items as [Any]: self = .array(items.map(JSONValue.init))
        case let dictionary as [String: Any]: self = .object(dictionary.mapValues(JSONValue.init))
        default: self = .null
        }
    }

    // MARK: Navigation

    subscript(key: String) -> JSONValue? {
        if case .object(let dictionary) = self { return dictionary[key] }
        return nil
    }

    subscript(index: Int) -> JSONValue? {
        if case .array(let items) = self, items.indices.contains(index) { return items[index] }
        return nil
    }

    /// Returns the first non-null value among several candidate keys. Useful when
    /// DSM releases renamed a field (`size_total` vs `total_size`).
    func first(_ keys: String...) -> JSONValue? {
        for key in keys {
            if let value = self[key], !value.isNull { return value }
        }
        return nil
    }

    // MARK: Lenient accessors

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    var string: String? {
        switch self {
        case .string(let value): return value
        case .int(let value): return String(value)
        case .double(let value):
            if value.rounded() == value, abs(value) < 1e15 { return String(Int64(value)) }
            return String(value)
        case .bool(let value): return value ? "true" : "false"
        default: return nil
        }
    }

    /// A non-empty trimmed string, treating DSM's `"NULL"` placeholder as missing.
    var nonEmptyString: String? {
        guard let raw = string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              raw.uppercased() != "NULL" else { return nil }
        return raw
    }

    var int64: Int64? {
        switch self {
        case .int(let value): return value
        case .double(let value):
            guard value.isFinite, abs(value) < 9.2e18 else { return nil }
            return Int64(value)
        case .string(let value):
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            if let parsed = Int64(trimmed) { return parsed }
            if let parsed = Double(trimmed), parsed.isFinite, abs(parsed) < 9.2e18 { return Int64(parsed) }
            return nil
        case .bool(let value): return value ? 1 : 0
        default: return nil
        }
    }

    var int: Int? { int64.flatMap { Int(exactly: $0) } }

    var double: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value.isFinite ? value : nil
        case .string(let value):
            let trimmed = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
            return Double(trimmed).flatMap { $0.isFinite ? $0 : nil }
        case .bool(let value): return value ? 1 : 0
        default: return nil
        }
    }

    var bool: Bool? {
        switch self {
        case .bool(let value): return value
        case .int(let value): return value != 0
        case .double(let value): return value != 0
        case .string(let value):
            switch value.lowercased().trimmingCharacters(in: .whitespaces) {
            case "true", "yes", "1", "on", "enabled": return true
            case "false", "no", "0", "off", "disabled", "": return false
            default: return nil
            }
        default: return nil
        }
    }

    var array: [JSONValue]? {
        if case .array(let items) = self { return items }
        return nil
    }

    var object: [String: JSONValue]? {
        if case .object(let dictionary) = self { return dictionary }
        return nil
    }

    /// Interprets Unix timestamps (seconds or milliseconds, numeric or string),
    /// ISO 8601 strings, and DSM's `yyyy-MM-dd HH:mm:ss` / `yyyy/MM/dd` forms.
    /// Zero and negative timestamps are treated as "not provided".
    var date: Date? {
        if let numeric = double, !(self.string?.contains("-") ?? false), !(self.string?.contains("/") ?? false) {
            guard numeric > 0 else { return nil }
            let seconds = numeric > 1e12 ? numeric / 1000 : numeric
            return Date(timeIntervalSince1970: seconds)
        }
        guard let text = nonEmptyString else { return nil }
        if let date = try? Date(text, strategy: .iso8601) { return date }
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy/MM/dd HH:mm:ss", "yyyy-MM-dd", "yyyy/MM/dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .current
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    // MARK: Serialization

    /// Compact JSON text for this value (used for JSON-format request parameters
    /// and fixtures).
    var jsonText: String {
        switch self {
        case .null: return "null"
        case .bool(let value): return value ? "true" : "false"
        case .int(let value): return String(value)
        case .double(let value): return String(value)
        case .string(let value): return JSONValue.quote(value)
        case .array(let items): return "[" + items.map(\.jsonText).joined(separator: ",") + "]"
        case .object(let dictionary):
            let body = dictionary.keys.sorted().map { JSONValue.quote($0) + ":" + dictionary[$0]!.jsonText }
            return "{" + body.joined(separator: ",") + "}"
        }
    }

    static func quote(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case let s where s.value < 0x20:
                result += String(format: "\\u%04x", s.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }
}

extension JSONValue: Decodable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral, ExpressibleByFloatLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int64) { self = .int(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
    init(nilLiteral: ()) { self = .null }
    init(floatLiteral value: Double) { self = .double(value) }
}
