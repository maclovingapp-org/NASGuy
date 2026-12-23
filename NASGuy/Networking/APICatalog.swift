import Foundation

/// How an API expects its parameters, as advertised by `SYNO.API.Info`.
enum RequestFormat: String, Sendable, Equatable {
    /// Values are sent as-is.
    case plain
    /// Values are JSON literals (`requestFormat: "JSON"` in DSM 7).
    case json
}

/// One entry from `SYNO.API.Info`.
struct APIDescriptor: Sendable, Equatable {
    var name: String
    var path: String
    var minVersion: Int
    var maxVersion: Int
    var requestFormat: RequestFormat
}

/// In-memory catalog of the APIs a connected NAS advertises. Built once per
/// connection from `SYNO.API.Info` and used to negotiate every call.
struct APICatalog: Sendable, Equatable {
    private(set) var descriptors: [String: APIDescriptor]

    init(descriptors: [String: APIDescriptor] = [:]) {
        self.descriptors = descriptors
    }

    /// The discovery API itself is always at `query.cgi`, version 1.
    static let infoDescriptor = APIDescriptor(name: "SYNO.API.Info", path: "query.cgi", minVersion: 1, maxVersion: 1, requestFormat: .plain)

    static let bootstrap = APICatalog(descriptors: ["SYNO.API.Info": infoDescriptor])

    /// Parses the `data` object of a `SYNO.API.Info` query response. Entries
    /// with missing paths or versions are skipped rather than failing the
    /// whole catalog.
    static func parse(_ data: JSONValue) -> APICatalog {
        guard let entries = data.object else { return .bootstrap }
        var descriptors: [String: APIDescriptor] = [:]
        for (name, value) in entries {
            guard let path = value["path"]?.nonEmptyString,
                  let minVersion = value.first("minVersion", "min_version")?.int,
                  let maxVersion = value.first("maxVersion", "max_version")?.int,
                  minVersion <= maxVersion else { continue }
            let format: RequestFormat = value["requestFormat"]?.string?.uppercased() == "JSON" ? .json : .plain
            descriptors[name] = APIDescriptor(name: name, path: path, minVersion: minVersion, maxVersion: maxVersion, requestFormat: format)
        }
        if descriptors["SYNO.API.Info"] == nil { descriptors["SYNO.API.Info"] = infoDescriptor }
        return APICatalog(descriptors: descriptors)
    }

    func descriptor(for api: String) -> APIDescriptor? { descriptors[api] }

    func contains(_ api: String) -> Bool { descriptors[api] != nil }

    var count: Int { descriptors.count }

    /// Chooses the highest version supported by both the NAS and NAS Guy.
    func negotiate(_ api: String, supported: ClosedRange<Int>) throws -> Int {
        guard let descriptor = descriptors[api] else {
            throw DSMError.apiUnavailable(APICatalog.featureName(for: api))
        }
        let lower = max(descriptor.minVersion, supported.lowerBound)
        let upper = min(descriptor.maxVersion, supported.upperBound)
        guard lower <= upper else {
            throw DSMError.unsupportedAPIVersion(APICatalog.featureName(for: api))
        }
        return upper
    }

    /// Human-readable feature name for an API, used in error messages.
    static func featureName(for api: String) -> String {
        if api.hasPrefix("SYNO.FileStation.Sharing") { return "share links" }
        if api.hasPrefix("SYNO.FileStation.Search") { return "search" }
        if api.hasPrefix("SYNO.FileStation") { return "File Station" }
        if api.hasPrefix("SYNO.DownloadStation") { return "Download Station" }
        if api.hasPrefix("SYNO.Storage") { return "storage information" }
        if api == "SYNO.Core.System.Utilization" { return "performance monitoring" }
        if api.hasPrefix("SYNO.Core.System") || api.hasPrefix("SYNO.DSM.Info") { return "system information" }
        if api.hasPrefix("SYNO.API.Auth") { return "sign-in" }
        return "this feature"
    }
}
