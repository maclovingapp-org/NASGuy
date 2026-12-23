import Foundation

/// DSM login session names. Separate sessions are kept per service context
/// because older DSM releases scope a session's permissions to the package it
/// was created for.
enum SessionContext: String, Sendable, Hashable, CaseIterable {
    case fileStation = "FileStation"
    case downloadStation = "DownloadStation"
    case core = "Core"
}

/// A request parameter value, encoded according to the API's advertised
/// request format.
enum ParamValue: Sendable, Equatable {
    case string(String)
    case int(Int64)
    case bool(Bool)
    /// A list encoded as a JSON array (`["/a","/b"]`).
    case list([String])
    /// A list encoded as a comma-separated string with `\` escaping, as the
    /// version-1 File Station and Download Station APIs expect.
    case commaList([String])
    /// Pre-encoded JSON (used rarely, e.g. nested objects).
    case rawJSON(String)
}

struct RequestParameter: Sendable, Equatable {
    var name: String
    var value: ParamValue
}

/// A single Synology Web API call.
struct SynologyRequest: Sendable {
    var api: String
    var method: String
    var version: Int
    var parameters: [RequestParameter]
    /// The session context whose `_sid` must accompany the call; `nil` for
    /// unauthenticated calls such as `SYNO.API.Info`.
    var context: SessionContext?
    var timeout: TimeInterval

    init(api: String, method: String, version: Int, parameters: [RequestParameter] = [],
         context: SessionContext?, timeout: TimeInterval = 30) {
        self.api = api
        self.method = method
        self.version = version
        self.parameters = parameters
        self.context = context
        self.timeout = timeout
    }

    mutating func add(_ name: String, _ value: ParamValue) {
        parameters.append(RequestParameter(name: name, value: value))
    }

    func adding(_ name: String, _ value: ParamValue) -> SynologyRequest {
        var copy = self
        copy.add(name, value)
        return copy
    }

    func value(of name: String) -> ParamValue? {
        parameters.last(where: { $0.name == name })?.value
    }
}

/// Encodes requests into `application/x-www-form-urlencoded` POST bodies.
enum RequestEncoder {
    /// Framework parameters are never JSON-quoted regardless of format.
    static let frameworkParameters: Set<String> = ["api", "method", "version", "_sid", "SynoToken"]

    static func formFields(for request: SynologyRequest, format: RequestFormat, sid: String?) -> [(String, String)] {
        var fields: [(String, String)] = [
            ("api", request.api),
            ("version", String(request.version)),
            ("method", request.method),
        ]
        for parameter in request.parameters {
            fields.append((parameter.name, encode(parameter.value, format: format)))
        }
        if let sid { fields.append(("_sid", sid)) }
        return fields
    }

    static func formBody(for request: SynologyRequest, format: RequestFormat, sid: String?) -> Data {
        let fields = formFields(for: request, format: format, sid: sid)
        return Data(fields.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }.joined(separator: "&").utf8)
    }

    /// Encodes one value. With `.json`, strings become JSON string literals so
    /// DSM can't misread a folder named `123` or `true` as a number or bool.
    static func encode(_ value: ParamValue, format: RequestFormat) -> String {
        switch (value, format) {
        case (.string(let text), .plain): return text
        case (.string(let text), .json): return JSONValue.quote(text)
        case (.int(let number), _): return String(number)
        case (.bool(let flag), _): return flag ? "true" : "false"
        case (.list(let items), _): return "[" + items.map(JSONValue.quote).joined(separator: ",") + "]"
        case (.commaList(let items), .plain): return commaJoin(items)
        case (.commaList(let items), .json): return JSONValue.quote(commaJoin(items))
        case (.rawJSON(let json), _): return json
        }
    }

    /// Joins items with commas, escaping `\` and `,` as the v1 APIs require.
    static func commaJoin(_ items: [String]) -> String {
        items.map { $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ",", with: "\\,") }
            .joined(separator: ",")
    }

    private static let formAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._*")
        return set
    }()

    static func percentEncode(_ text: String) -> String {
        // Restrict to ASCII alphanumerics; CharacterSet.alphanumerics includes non-ASCII letters.
        var result = ""
        for byte in text.utf8 {
            let scalar = Unicode.Scalar(byte)
            if byte < 0x80, formAllowed.contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else {
                result += String(format: "%%%02X", byte)
            }
        }
        return result
    }
}
