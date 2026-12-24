import Foundation

/// Low-level Synology Web API client for one endpoint.
///
/// Responsibilities: API discovery, request encoding per the advertised
/// request format, envelope validation, and error mapping. It knows nothing
/// about sessions beyond attaching the one it is given; the session pool owns
/// authentication and session renewal.
actor DSMAPIClient {
    nonisolated let endpoint: Endpoint
    nonisolated let transport: HTTPTransport
    private(set) var catalog: APICatalog

    init(endpoint: Endpoint, transport: HTTPTransport, catalog: APICatalog = .bootstrap) {
        self.endpoint = endpoint
        self.transport = transport
        self.catalog = catalog
    }

    // MARK: Discovery

    /// Queries `SYNO.API.Info` and replaces the catalog.
    @discardableResult
    func discover() async throws -> APICatalog {
        let request = SynologyRequest(api: "SYNO.API.Info", method: "query", version: 1,
                                      parameters: [RequestParameter(name: "query", value: .string("all"))],
                                      context: nil, timeout: 15)
        let data = try await send(request, session: nil, descriptor: APICatalog.infoDescriptor)
        let parsed = APICatalog.parse(data)
        guard parsed.contains("SYNO.API.Auth") else {
            throw DSMError.malformedResponse("The endpoint didn't advertise DSM sign-in")
        }
        catalog = parsed
        return parsed
    }

    func setCatalog(_ catalog: APICatalog) {
        self.catalog = catalog
    }

    /// Confirms an endpoint answers like DSM: `SYNO.API.Info` must succeed and
    /// advertise `SYNO.API.Auth`. No credentials are involved.
    static func probe(endpoint: Endpoint, transport: HTTPTransport, timeout: TimeInterval) async throws {
        let request = SynologyRequest(api: "SYNO.API.Info", method: "query", version: 1,
                                      parameters: [RequestParameter(name: "query", value: .string("SYNO.API.Auth,SYNO.API.Info"))],
                                      context: nil, timeout: timeout)
        let body = RequestEncoder.formBody(for: request, format: .plain, sid: nil)
        let response = try await transport.send(HTTPRequest(url: endpoint.url(forPath: "query.cgi"), body: body, timeout: timeout))
        guard response.status == 200 else { throw DSMError.httpStatus(response.status) }
        let data = try SynologyResponse.decode(response.body, api: "SYNO.API.Info")
        guard data["SYNO.API.Auth"] != nil else {
            throw DSMError.malformedResponse("Not a DSM endpoint")
        }
    }

    // MARK: Calls

    func negotiate(_ api: String, supported: ClosedRange<Int>) throws -> Int {
        try catalog.negotiate(api, supported: supported)
    }

    func descriptor(for api: String) -> APIDescriptor? {
        catalog.descriptor(for: api)
    }

    func send(_ request: SynologyRequest, session: SynologySession?) async throws -> JSONValue {
        guard let descriptor = catalog.descriptor(for: request.api) else {
            throw DSMError.apiUnavailable(APICatalog.featureName(for: request.api))
        }
        return try await send(request, session: session, descriptor: descriptor)
    }

    private func send(_ request: SynologyRequest, session: SynologySession?, descriptor: APIDescriptor) async throws -> JSONValue {
        let body = RequestEncoder.formBody(for: request, format: descriptor.requestFormat, sid: session?.sid)
        let http = HTTPRequest(url: endpoint.url(forPath: descriptor.path), headers: headers(for: session), body: body, timeout: request.timeout)
        let response = try await transport.send(http)
        guard response.status == 200 else {
            Log.network.error("HTTP \(response.status, privacy: .public) from \(request.api, privacy: .public).\(request.method, privacy: .public)")
            throw DSMError.httpStatus(response.status)
        }
        do {
            return try SynologyResponse.decode(response.body, api: request.api)
        } catch let error as DSMError {
            if case .malformedResponse = error {
                DiagnosticJournal.note("network", .warning, "Malformed response from \(request.api).\(request.method) v\(request.version)")
            }
            throw error
        }
    }

    /// Streams a binary response (File Station download, thumbnails) into a
    /// file. DSM reports errors for these calls as a JSON envelope instead of
    /// file data, which is detected and decoded.
    func download(_ request: SynologyRequest, session: SynologySession?, into fileURL: URL,
                  progress: @escaping TransferProgressHandler) async throws -> DownloadResult {
        guard let descriptor = catalog.descriptor(for: request.api) else {
            throw DSMError.apiUnavailable(APICatalog.featureName(for: request.api))
        }
        let body = RequestEncoder.formBody(for: request, format: descriptor.requestFormat, sid: session?.sid)
        let http = HTTPRequest(url: endpoint.url(forPath: descriptor.path), headers: headers(for: session), body: body, timeout: request.timeout)
        let result = try await transport.download(http, into: fileURL, progress: progress)
        guard result.status == 200 else { throw DSMError.httpStatus(result.status) }
        // Whatever type it's labelled as (some DSM releases send errors as text/plain): saving the message as
        // the file would replace a good copy with it. A file that merely looks like one is an attachment.
        if !result.isAttachment, result.bytesWritten < 65_536 {
            let data = (try? Data(contentsOf: fileURL)) ?? Data()
            if data.first(where: { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }) == UInt8(ascii: "{"),
               let root = try? JSONValue.parse(data), root["success"]?.bool == false {
                _ = try SynologyResponse.unwrap(root, api: request.api)
            }
        }
        return result
    }

    /// Sends a streamed multipart upload. Form fields are always plain-encoded;
    /// DSM parses multipart fields literally.
    func upload(_ request: SynologyRequest, session: SynologySession?, file: MultipartBody.FilePart,
                progress: @escaping TransferProgressHandler) async throws -> JSONValue {
        guard let descriptor = catalog.descriptor(for: request.api) else {
            throw DSMError.apiUnavailable(APICatalog.featureName(for: request.api))
        }
        var fields = RequestEncoder.formFields(for: request, format: .plain, sid: nil)
        if let session { fields.append(("_sid", session.sid)) }
        let body = MultipartBody(fields: fields, file: file)
        let http = HTTPRequest(url: endpoint.url(forPath: descriptor.path), headers: headers(for: session), body: nil, timeout: max(request.timeout, 120))
        let response = try await transport.upload(http, body: body, progress: progress)
        guard response.status == 200 else { throw DSMError.httpStatus(response.status) }
        return try SynologyResponse.decode(response.body, api: request.api)
    }

    private func headers(for session: SynologySession?) -> [String: String] {
        var headers: [String: String] = ["Accept": "application/json"]
        if let token = session?.synoToken { headers["X-SYNO-TOKEN"] = token }
        return headers
    }
}
