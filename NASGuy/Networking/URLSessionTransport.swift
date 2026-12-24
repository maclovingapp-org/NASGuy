import Foundation

/// Live HTTP transport for one NAS profile.
///
/// - Uses an ephemeral configuration: no cookie storage, no response cache,
///   nothing written to disk.
/// - Server trust goes through `CertificateTrustEvaluator` (system trust, then
///   an explicit per-profile pin). Trust failures become typed errors carrying
///   the certificate details.
/// - Downloads stream straight into a file handle; uploads stream from disk
///   through `MultipartStreamPump`.
final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    // Invariant: `session` and `trust` are immutable after init; URLSession is thread-safe.
    let trust: CertificateTrustEvaluator
    private let session: URLSession

    init(trust: CertificateTrustEvaluator) {
        self.trust = trust
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60 * 60 * 24
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpAdditionalHeaders = ["User-Agent": "NASGuy/1.0 (Macintosh)"]
        let queue = OperationQueue()
        queue.name = "NASGuy.URLSessionTransport"
        queue.maxConcurrentOperationCount = 4
        session = URLSession(configuration: configuration, delegate: trust, delegateQueue: queue)
    }

    func invalidate() {
        session.invalidateAndCancel()
    }

    private func urlRequest(_ request: HTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        if let body = request.body {
            urlRequest.httpBody = body
            if urlRequest.value(forHTTPHeaderField: "Content-Type") == nil {
                urlRequest.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
        }
        return urlRequest
    }

    /// Converts transport failures into typed errors, preferring a recorded
    /// certificate decision over the generic cancellation URLSession reports.
    private func translate(_ error: Error, url: URL) -> DSMError {
        let authority = "\(url.host() ?? ""):\(url.port ?? (url.scheme == "https" ? 443 : 80))"
        if let trustError = trust.takeFailure(authority: authority) { return trustError }
        if Task.isCancelled { return .cancelled }
        // A LAN address failing as "not connected" (ENETDOWN) while the Mac
        // is online is macOS Local Network privacy, not a real outage.
        if let urlError = error as? URLError, urlError.code == .notConnectedToInternet,
           AddressClassifier.isLocal(url.host() ?? "") {
            return .localNetworkAccessDenied
        }
        return error.asDSMError
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        do {
            let (data, response) = try await session.data(for: urlRequest(request))
            guard let http = response as? HTTPURLResponse else { throw DSMError.malformedResponse("Not HTTP") }
            return HTTPResponse(status: http.statusCode, headers: http.stringHeaders, body: data)
        } catch let error as DSMError {
            throw error
        } catch {
            throw translate(error, url: request.url)
        }
    }

    func download(_ request: HTTPRequest, into fileURL: URL, progress: @escaping TransferProgressHandler) async throws -> DownloadResult {
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        let handle: FileHandle
        do { handle = try FileHandle(forWritingTo: fileURL) } catch { throw DSMError.localDestinationUnavailable }
        let delegate = StreamingDownloadDelegate(handle: handle, progress: progress)
        let task = session.dataTask(with: urlRequest(request))
        task.delegate = delegate
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    delegate.result.wait(with: continuation)
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
        } catch let error as DSMError {
            throw error
        } catch {
            throw translate(error, url: request.url)
        }
    }

    func upload(_ request: HTTPRequest, body: MultipartBody, progress: @escaping TransferProgressHandler) async throws -> HTTPResponse {
        let source = SourceFailure()
        let pump = MultipartStreamPump(body: body) { source.task?.cancel() }
        var urlRequest = urlRequest(HTTPRequest(url: request.url, method: "POST", headers: request.headers, body: nil, timeout: request.timeout))
        urlRequest.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(String(body.contentLength), forHTTPHeaderField: "Content-Length")
        urlRequest.httpBodyStream = pump.inputStream
        let delegate = StreamingUploadDelegate(pump: pump, total: body.contentLength, progress: progress)
        let task = session.uploadTask(withStreamedRequest: urlRequest)
        task.delegate = delegate
        source.task = task
        defer { pump.finish() }
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    delegate.result.wait(with: continuation)
                    pump.start()
                    task.resume()
                }
            } onCancel: {
                pump.cancel()
                task.cancel()
            }
        } catch let error as DSMError {
            throw error
        } catch {
            if pump.didSourceFail, !Task.isCancelled { throw DSMError.localFileUnreadable(name: body.file.filename) }
            throw translate(error, url: request.url)
        }
    }
}

/// The upload to end when its local file can't be read to the end. Set before the pump starts.
private final class SourceFailure: @unchecked Sendable {
    // Invariant: written once, before the pump's thread that reads it is started.
    var task: URLSessionTask?
}

/// A continuation resumed once, with a result that may arrive before the continuation does: a task that
/// is cancelled as it's created can finish before anyone waits for it, and the transfer then never ended.
final class SingleResult<Value: Sendable>: @unchecked Sendable {
    // Invariant: everything is only accessed while holding `lock`.
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var early: Result<Value, Error>?
    private var isFinished = false

    func wait(with continuation: CheckedContinuation<Value, Error>) {
        let ready = lock.withLock { () -> Result<Value, Error>? in
            guard let early else { self.continuation = continuation; return nil }
            self.early = nil
            return early
        }
        if let ready { continuation.resume(with: ready) }
    }

    func finish(_ result: Result<Value, Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<Value, Error>? in
            guard !isFinished else { return nil }
            isFinished = true
            if continuation == nil { early = result }
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: result)
    }
}

private extension HTTPURLResponse {
    var stringHeaders: [String: String] {
        var result: [String: String] = [:]
        for (key, value) in allHeaderFields {
            if let key = key as? String { result[key] = "\(value)" }
        }
        return result
    }
}

/// Writes each received chunk straight to disk. Delegate callbacks arrive
/// serially on the session's delegate queue.
///
/// `@unchecked Sendable` invariant: mutable state is only touched from the
/// serial delegate callbacks; `result` does its own locking.
private final class StreamingDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let handle: FileHandle
    private let progress: TransferProgressHandler
    let result = SingleResult<DownloadResult>()
    private var written: Int64 = 0
    private var expected: Int64?
    private var status = 0
    private var contentType: String?
    private var isAttachment = false
    private var writeError: DSMError?
    private var lastReport = Date.distantPast

    init(handle: FileHandle, progress: @escaping TransferProgressHandler) {
        self.handle = handle
        self.progress = progress
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        if let http = response as? HTTPURLResponse {
            status = http.statusCode
            contentType = http.value(forHTTPHeaderField: "Content-Type")
            isAttachment = http.value(forHTTPHeaderField: "Content-Disposition") != nil
            expected = http.expectedContentLength > 0 ? http.expectedContentLength : nil
        }
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard writeError == nil else { return }
        do {
            try handle.write(contentsOf: data)
            written += Int64(data.count)
            let now = Date()
            if now.timeIntervalSince(lastReport) > 0.1 {
                lastReport = now
                progress(written, expected)
            }
        } catch {
            writeError = (error as NSError).code == NSFileWriteOutOfSpaceError || (error as NSError).code == Int(ENOSPC)
                ? .insufficientLocalStorage : .localDestinationUnavailable
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskError = error
        do {
            // Flush to disk before reporting completion.
            try handle.synchronize()
            try handle.close()
        } catch {
            if writeError == nil, taskError == nil { writeError = .localDestinationUnavailable }
        }
        if let writeError {
            result.finish(.failure(writeError))
        } else if let taskError {
            result.finish(.failure(taskError))
        } else {
            progress(written, expected)
            result.finish(.success(DownloadResult(status: status, contentType: contentType, bytesWritten: written, expectedLength: expected,
                                                    isAttachment: isAttachment)))
        }
    }
}

/// Collects the upload response and reports bytes sent.
///
/// `@unchecked Sendable` invariant: see `StreamingDownloadDelegate`.
private final class StreamingUploadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let pump: MultipartStreamPump
    private let total: Int64
    private let progress: TransferProgressHandler
    let result = SingleResult<HTTPResponse>()
    private var responseData = Data()
    private var status = 0
    private var headers: [String: String] = [:]

    init(pump: MultipartStreamPump, total: Int64, progress: @escaping TransferProgressHandler) {
        self.pump = pump
        self.total = total
        self.progress = progress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping @Sendable (InputStream?) -> Void) {
        // The body is a one-shot stream; a retry would need a fresh pump, so
        // refuse and let the transfer fail visibly rather than resend silently.
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        progress(totalBytesSent, total)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        if let http = response as? HTTPURLResponse {
            status = http.statusCode
            for (key, value) in http.allHeaderFields { if let key = key as? String { headers[key] = "\(value)" } }
        }
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // Upload responses are small JSON envelopes; cap defensively.
        if responseData.count < 1_048_576 { responseData.append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        pump.cancel()
        if let error {
            result.finish(.failure(error))
        } else {
            result.finish(.success(HTTPResponse(status: status, headers: headers, body: responseData)))
        }
    }
}
