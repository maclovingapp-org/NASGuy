import Foundation

/// Decodes the Synology response envelope:
/// `{"success": true, "data": {…}}` or `{"success": false, "error": {"code": 119}}`.
///
/// A call succeeds only when the HTTP exchange succeeded *and* the envelope
/// reports success; HTTP 200 alone is never treated as success.
enum SynologyResponse {
    static func decode(_ body: Data, api: String) throws -> JSONValue {
        let root = try JSONValue.parse(body)
        return try unwrap(root, api: api)
    }

    static func unwrap(_ root: JSONValue, api: String) throws -> JSONValue {
        guard let success = root["success"]?.bool else {
            throw DSMError.malformedResponse("Missing success flag")
        }
        if success {
            return root["data"] ?? .null
        }
        var code = root["error"]?["code"]?.int ?? 100
        let nested = root["error"]?["errors"]?.array ?? []
        let failedPaths = nested.compactMap { $0["path"]?.string }
        // File Station wraps specific causes (e.g. 414 "already exists") inside
        // generic operation failures such as 1100 "failed to create folder".
        if api.hasPrefix("SYNO.FileStation"), [1000, 1001, 1002, 1100, 1200].contains(code),
           let inner = nested.first?["code"]?.int, inner != code {
            code = inner
        }
        throw DSMErrorCodes.map(code: code, api: api, failedPaths: failedPaths)
    }
}

/// Translates DSM numeric error codes into typed errors. Codes 100–160 are
/// common to every API; 400+ codes are API-family specific and overlap, so
/// the API name decides the table.
enum DSMErrorCodes {
    static let invalidParameter = "Missing or invalid parameter"

    static let sessionExpiredCodes: Set<Int> = [106, 107, 119, 150]

    static func map(code: Int, api: String, failedPaths: [String] = []) -> DSMError {
        if code < 400, let common = common(code, api: api) { return common }
        if api.hasPrefix("SYNO.API.Auth") { return auth(code, api: api) }
        if api.hasPrefix("SYNO.FileStation") { return fileStation(code, api: api, failedPaths: failedPaths) }
        if api.hasPrefix("SYNO.DownloadStation") { return downloadStation(code, api: api) }
        return .server(code: code, api: api)
    }

    private static func common(_ code: Int, api: String) -> DSMError? {
        switch code {
        case 102, 103: return .apiUnavailable(APICatalog.featureName(for: api))
        case 104: return .unsupportedAPIVersion(APICatalog.featureName(for: api))
        case 105: return .permissionDenied(feature: APICatalog.featureName(for: api))
        case 106, 107, 119, 150: return .sessionExpired
        case 109, 110, 111, 117, 118: return .timeout
        case 115: return .permissionDenied(feature: "uploads")
        case 101, 114, 120: return .malformedResponse(invalidParameter)
        default: return nil
        }
    }

    private static func auth(_ code: Int, api: String) -> DSMError {
        switch code {
        case 400: .invalidCredentials
        case 401: .disabledAccount
        case 402: .permissionDenied(feature: nil)
        case 403: .otpRequired
        case 404: .invalidOTP
        case 406: .otpEnforced
        case 407: .blockedSourceIP
        case 408, 409: .passwordExpired
        case 410: .passwordChangeRequired
        default: .server(code: code, api: api)
        }
    }

    private static func fileStation(_ code: Int, api: String, failedPaths: [String]) -> DSMError {
        let name = failedPaths.first.map(RemotePath.lastComponent) ?? "The item"
        switch code {
        case 403, 404, 405, 407, 411: return .permissionDenied(feature: nil)
        case 408, 599: return .fileNotFound
        case 402, 421: return .timeout
        case 412, 413, 418, 419, 420, 1006: return .invalidName
        case 414, 1003, 1004, 1805: return .fileConflict(name: name)
        case 415, 416, 1007, 1804: return .insufficientNASStorage
        case 2000: return .fileNotFound
        case 2001: return .server(code: code, api: api)
        default: return .server(code: code, api: api)
        }
    }

    private static func downloadStation(_ code: Int, api: String) -> DSMError {
        switch code {
        case 402: .permissionDenied(feature: "the destination folder")
        case 403, 408: .fileNotFound
        case 404: .fileNotFound
        default: .server(code: code, api: api)
        }
    }

    /// Specific explanations for File Station and Download Station codes that
    /// otherwise map to `.server`.
    static func explanation(code: Int, api: String) -> String? {
        if api.hasPrefix("SYNO.DownloadStation") {
            switch code {
            case 400: return "Download Station couldn’t accept the uploaded file."
            case 401: return "Download Station has reached its maximum number of tasks."
            case 405: return "That action isn’t possible for this task right now."
            case 406: return "Download Station doesn’t have a default destination. Choose a destination folder."
            case 407: return "Download Station couldn’t set the destination folder."
            default: return nil
            }
        }
        if api.hasPrefix("SYNO.FileStation") {
            switch code {
            case 1000: return "The copy couldn’t be completed."
            case 1001: return "The move couldn’t be completed."
            case 1002: return "An error occurred at the destination."
            case 1100: return "The folder couldn’t be created."
            case 1101: return "The NAS has reached its limit of folders."
            case 1200: return "The item couldn’t be renamed."
            case 1800, 1801, 1802, 1803: return "The upload was interrupted."
            case 2001: return "The NAS has too many share links. Remove some in DSM and try again."
            case 2002: return "The NAS couldn’t access share links."
            default: return nil
            }
        }
        return nil
    }
}
