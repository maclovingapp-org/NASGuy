import Foundation

/// A transport-level HTTP request. Synology calls are always POST with a form
/// body so credentials and session identifiers never appear in URLs.
struct HTTPRequest: Sendable {
    var url: URL
    var method: String = "POST"
    var headers: [String: String] = [:]
    var body: Data?
    var timeout: TimeInterval = 30
}

struct HTTPResponse: Sendable {
    var status: Int
    var headers: [String: String]
    var body: Data

    func header(_ name: String) -> String? {
        headers.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value
    }
}

struct DownloadResult: Sendable {
    var status: Int
    var contentType: String?
    var bytesWritten: Int64
    var expectedLength: Int64?
    /// The server said this is a file (`Content-Disposition`), so it isn't an error message.
    var isAttachment = false
}

/// Progress callbacks run on arbitrary threads and must be cheap.
typealias TransferProgressHandler = @Sendable (_ completed: Int64, _ total: Int64?) -> Void

/// The boundary between NAS Guy's protocol code and the network. The live
/// implementation uses `URLSession`; tests and fixture mode supply
/// deterministic implementations so everything above this layer runs for real.
protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse

    /// Streams the response body into `fileURL` (created or truncated) without
    /// holding it in memory.
    func download(_ request: HTTPRequest, into fileURL: URL, progress: @escaping TransferProgressHandler) async throws -> DownloadResult

    /// Streams a multipart body (including a file part read in chunks).
    func upload(_ request: HTTPRequest, body: MultipartBody, progress: @escaping TransferProgressHandler) async throws -> HTTPResponse

    /// Releases resources (sessions, connections).
    func invalidate()
}

/// A multipart/form-data body whose file part is streamed from disk.
struct MultipartBody: Sendable {
    struct FilePart: Sendable {
        var fieldName: String
        var filename: String
        var contentType: String
        var fileURL: URL
        var length: Int64
    }

    let boundary: String
    var fields: [(String, String)]
    var file: FilePart

    init(fields: [(String, String)], file: FilePart, boundary: String = "NASGuyBoundary-" + UUID().uuidString) {
        self.fields = fields
        self.file = file
        self.boundary = boundary
    }

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    /// Everything before the file bytes: the text fields followed by the file
    /// part header. DSM requires the file part to be last.
    var head: Data {
        var data = Data()
        for (name, value) in fields {
            data.append("--\(boundary)\r\n")
            data.append("Content-Disposition: form-data; name=\"\(MultipartBody.escape(name))\"\r\n\r\n")
            data.append(value)
            data.append("\r\n")
        }
        data.append("--\(boundary)\r\n")
        data.append("Content-Disposition: form-data; name=\"\(MultipartBody.escape(file.fieldName))\"; filename=\"\(MultipartBody.escape(file.filename))\"\r\n")
        data.append("Content-Type: \(file.contentType)\r\n\r\n")
        return data
    }

    var tail: Data {
        Data("\r\n--\(boundary)--\r\n".utf8)
    }

    var contentLength: Int64 {
        Int64(head.count) + file.length + Int64(tail.count)
    }

    /// Browser-compatible quoting for Content-Disposition values: quotes and
    /// line breaks are percent-encoded; other UTF-8 is sent as-is.
    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }
}

private extension Data {
    mutating func append(_ string: String) {
        append(contentsOf: Array(string.utf8))
    }
}

/// Produces a bounded-memory `InputStream` for a multipart body using a bound
/// stream pair. A dedicated thread copies the head, the file in 256 KB
/// chunks, and the tail into the output side; `URLSession` reads the input
/// side. A thread (not a task) is used because `OutputStream.write` blocks
/// until the reader drains the buffer, which must not happen on the
/// cooperative thread pool.
final class MultipartStreamPump: @unchecked Sendable {
    // Invariant: `cancelled` is only accessed while holding `lock`; streams are
    // owned by the pump thread after `start()`.
    private let body: MultipartBody
    private let lock = NSLock()
    private var cancelled = false
    private var sourceFailed = false
    let inputStream: InputStream
    private let outputStream: OutputStream
    static let chunkSize = 256 * 1024

    init(body: MultipartBody, onSourceFailure: @escaping @Sendable () -> Void = {}) {
        self.body = body
        self.onSourceFailure = onSourceFailure
        var input: InputStream?
        var output: OutputStream?
        Stream.getBoundStreams(withBufferSize: MultipartStreamPump.chunkSize, inputStream: &input, outputStream: &output)
        inputStream = input!
        outputStream = output!
    }

    func start() {
        let thread = Thread { [self] in self.pump() }
        thread.name = "NASGuy.MultipartStreamPump"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }

    /// Ends the pump once the request is over. A request cancelled before it began to read leaves the pump's
    /// thread waiting for room in the stream, for good, unless the reading side is closed.
    func finish() {
        cancel()
        // Closing one that was never opened doesn't wake the writer.
        if inputStream.streamStatus == .notOpen { inputStream.open() }
        inputStream.close()
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    /// Whether the local file ended early or couldn't be read. The request then promised more bytes than
    /// there are and can only time out, so `onSourceFailure` lets its owner end it.
    var didSourceFail: Bool { lock.withLock { sourceFailed } }
    private let onSourceFailure: @Sendable () -> Void

    private func failSource() {
        lock.withLock { sourceFailed = true }
        onSourceFailure()
    }

    private func pump() {
        outputStream.open()
        defer { outputStream.close() }
        guard write(body.head) else { return }
        guard let handle = try? FileHandle(forReadingFrom: body.file.fileURL) else { failSource(); return }
        defer { try? handle.close() }
        var remaining = body.file.length
        while remaining > 0, !isCancelled {
            let count = Int(min(Int64(MultipartStreamPump.chunkSize), remaining))
            guard let chunk = try? handle.read(upToCount: count), !chunk.isEmpty else { failSource(); return }
            guard write(chunk) else { return }
            remaining -= Int64(chunk.count)
        }
        guard !isCancelled else { return }
        _ = write(body.tail)
    }

    /// Blocking write of the whole buffer. Returns false on stream error or cancellation.
    private func write(_ data: Data) -> Bool {
        var offset = 0
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return true }
            while offset < data.count {
                if isCancelled { return false }
                let written = outputStream.write(base + offset, maxLength: data.count - offset)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }
}
