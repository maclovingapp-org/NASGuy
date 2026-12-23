#if DEBUG
import Foundation

/// HTTP transport backed by `FixtureNAS`. It parses the real form and
/// multipart bodies NAS Guy produces, simulates TLS trust decisions for the
/// fixture's self-signed host, and streams bytes for downloads and uploads so
/// the real transfer code paths run.
struct FixtureTransport: HTTPTransport {
    let nas: FixtureNAS
    let pinnedFingerprint: String?

    func invalidate() {}

    private func checkReachability(_ url: URL) async throws {
        let host = url.host() ?? ""
        if host == FixtureNAS.unreachableHost {
            try await Task.sleep(for: .milliseconds(400))
            throw DSMError.nasUnreachable
        }
        guard await nas.isReachable else {
            try await Task.sleep(for: .milliseconds(250))
            throw DSMError.nasUnreachable
        }
        if host == FixtureNAS.selfSignedHost {
            let expected = FixtureNAS.certificate.sha256Fingerprint
            if let pin = pinnedFingerprint.map(Fingerprint.normalize) {
                if pin != expected {
                    throw DSMError.certificateChanged(pinnedFingerprint: pin, presented: FixtureNAS.certificate)
                }
            } else {
                throw DSMError.untrustedCertificate(FixtureNAS.certificate)
            }
        }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await checkReachability(request.url)
        let params = FixtureTransport.parseForm(request.body ?? Data())
        let envelope = await nas.handle(host: request.url.host() ?? "", path: request.url.path(), params: params)
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data(envelope.jsonText.utf8))
    }

    func download(_ request: HTTPRequest, into fileURL: URL, progress: @escaping TransferProgressHandler) async throws -> DownloadResult {
        try await checkReachability(request.url)
        let params = FixtureTransport.parseForm(request.body ?? Data())
        if params["api"] == "SYNO.DownloadStation2.Task.Source" {
            let check = await nas.handle(host: request.url.host() ?? "", path: request.url.path(),
                                         params: ["api": "SYNO.FileStation.List", "method": "list_share", "version": "2",
                                                  "limit": "1", "_sid": params["_sid"] ?? ""])
            let id = FixtureNAS.decodeString(params["id"] ?? "")
            let body: Data
            let type: String
            if check["success"]?.bool != true {
                body = Data(check.jsonText.utf8); type = "application/json"
            } else if let torrent = await nas.torrentSource(id: id) {
                body = torrent; type = "application/x-bittorrent"
            } else {
                body = Data(#"{"success":false,"error":{"code":1906}}"#.utf8); type = "application/json"
            }
            try body.write(to: fileURL)
            return DownloadResult(status: 200, contentType: type, bytesWritten: Int64(body.count), expectedLength: Int64(body.count))
        }
        // Validate the session the same way ordinary calls do.
        let probe = await nas.handle(host: request.url.host() ?? "", path: request.url.path(),
                                     params: ["api": "SYNO.FileStation.List", "method": "getinfo", "version": "2",
                                              "path": params["path"] ?? "", "_sid": params["_sid"] ?? ""])
        if probe["success"]?.bool != true {
            let body = Data(probe.jsonText.utf8)
            try body.write(to: fileURL)
            return DownloadResult(status: 200, contentType: "application/json", bytesWritten: Int64(body.count), expectedLength: Int64(body.count))
        }
        if params["api"] == "SYNO.FileStation.Thumb" {
            let path = FixtureNAS.decodeString(params["path"] ?? "")
            let data = FixtureNAS.thumbnailPNG(seed: path)
            try data.write(to: fileURL)
            return DownloadResult(status: 200, contentType: "image/png", bytesWritten: Int64(data.count), expectedLength: Int64(data.count))
        }
        guard let payload = await nas.downloadPayload(params: params) else {
            let body = Data(#"{"success":false,"error":{"code":408}}"#.utf8)
            try body.write(to: fileURL)
            return DownloadResult(status: 200, contentType: "application/json", bytesWritten: Int64(body.count), expectedLength: nil)
        }
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        var written: Int64 = 0
        let chunk = Data(repeating: 0x4E, count: 256 * 1024)
        while written < payload.length {
            try Task.checkCancellation()
            let count = Int(min(Int64(chunk.count), payload.length - written))
            try handle.write(contentsOf: chunk.prefix(count))
            written += Int64(count)
            progress(written, payload.length)
            try await Task.sleep(for: .milliseconds(12))
        }
        try handle.synchronize()
        return DownloadResult(status: 200, contentType: "application/octet-stream", bytesWritten: written, expectedLength: payload.length)
    }

    func upload(_ request: HTTPRequest, body: MultipartBody, progress: @escaping TransferProgressHandler) async throws -> HTTPResponse {
        try await checkReachability(request.url)
        // Drain the real streaming body to exercise the bounded-memory path.
        let pump = MultipartStreamPump(body: body)
        let stream = pump.inputStream
        stream.open()
        pump.start()
        defer { stream.close(); pump.cancel() }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            total += Int64(read)
            progress(total, body.contentLength)
            if total % (1024 * 1024) < 65_536 { try await Task.sleep(for: .milliseconds(5)) }
        }
        guard total == body.contentLength else { throw DSMError.malformedResponse("Upload stream length mismatch") }

        var fields: [String: String] = [:]
        for (name, value) in body.fields { fields[name] = value }
        let sessionCheck = await nas.handle(host: request.url.host() ?? "", path: request.url.path(),
                                            params: ["api": "SYNO.FileStation.List", "method": "list_share", "version": "2",
                                                     "limit": "1", "_sid": fields["_sid"] ?? ""])
        let envelope: JSONValue
        if sessionCheck["success"]?.bool != true {
            envelope = sessionCheck
        } else if fields["api"] == "SYNO.DownloadStation2.Task" {
            // The DSM 7 form: JSON values, and the file part named by `file`.
            let valid = fields["type"] == "\"file\"" && fields["file"] == "[\"torrent\"]" && body.file.fieldName == "torrent"
                && fields["create_list"] == "false"
            let destination = fields["destination"].flatMap { (try? JSONValue.parse(Data($0.utf8)))?.string }
            envelope = valid ? await nas.acceptTorrent(filename: body.file.filename, destination: destination)
                             : ["success": false, "error": ["code": 101]]
        } else if fields["api"] == "SYNO.DownloadStation.Task" {
            // Like DSM 7, the older API refuses torrent files when Download
            // Station 2 is there to take them.
            envelope = ["success": false, "error": ["code": 101]]
        } else {
            envelope = await nas.acceptUpload(folder: fields["path"] ?? "/", filename: body.file.filename,
                                              length: body.file.length, overwrite: fields["overwrite"])
        }
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data(envelope.jsonText.utf8))
    }

    /// Parses an `application/x-www-form-urlencoded` body.
    static func parseForm(_ body: Data) -> [String: String] {
        var result: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = parts.first?.removingPercentEncoding else { continue }
            result[key] = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? "") : ""
        }
        return result
    }
}

struct FixtureTransportFactory: TransportFactory {
    let nas: FixtureNAS

    func makeTransport(for profile: NASProfile, pinnedFingerprint: String?) -> (HTTPTransport, CertificateTrustEvaluator?) {
        (FixtureTransport(nas: nas, pinnedFingerprint: pinnedFingerprint), nil)
    }
}

/// Deterministic QuickConnect answers for fixture mode.
struct FixtureQuickConnectResolver: QuickConnectResolving {
    func resolve(id: String, service: SynologyService) async throws -> [ConnectionCandidate] {
        try await Task.sleep(for: .milliseconds(300))
        switch id.lowercased() {
        case "nasguy-demo":
            return [
                ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: FixtureNAS.unreachableHost, port: 5001), route: .local, source: "lan-ip"),
                ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "nasguy-demo.direct.quickconnect.to", port: 5001), route: .directRemote, source: "smartdns-wan"),
            ]
        case "relay-only":
            return [
                ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: FixtureNAS.unreachableHost, port: 5001), route: .local, source: "lan-ip"),
                ConnectionCandidate(endpoint: Endpoint(scheme: "https", host: "relay-only.de3.quickconnect.to", port: 443), route: .relay, source: "relay-portal"),
            ]
        default:
            throw DSMError.quickConnectResolutionFailed("QuickConnect doesn’t recognize this ID. Check the spelling, and make sure QuickConnect is enabled in DSM.")
        }
    }
}
#endif
