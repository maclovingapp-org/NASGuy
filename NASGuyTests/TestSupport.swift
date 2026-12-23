import Foundation
import Security
import XCTest
@testable import NASGuy

private final class BundleToken {}

/// Loads sanitized DSM response fixtures bundled with the tests.
enum Fixture {
    static var bundle: Bundle { Bundle(for: BundleToken.self) }

    static func data(_ name: String) -> Data {
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        guard let url = bundle.url(forResource: parts[0], withExtension: parts.count > 1 ? parts[1] : "json") else {
            fatalError("Missing fixture \(name)")
        }
        return try! Data(contentsOf: url)
    }

    static func json(_ name: String) -> JSONValue {
        try! JSONValue.parse(data(name))
    }

    /// The `data` object of a success envelope.
    static func payload(_ name: String) -> JSONValue {
        json(name)["data"] ?? .null
    }

    static func certificate(_ name: String) -> SecCertificate {
        SecCertificateCreateWithData(nil, data("\(name).der") as CFData)!
    }

    static func trust(for certificates: [SecCertificate], host: String) -> SecTrust {
        var trust: SecTrust?
        SecTrustCreateWithCertificates(certificates as CFArray, SecPolicyCreateSSL(true, host as CFString), &trust)
        return trust!
    }
}

/// A request as seen on the wire, decoded for assertions.
struct RecordedRequest: Sendable {
    var url: URL
    var headers: [String: String]
    var form: [String: String]
    var rawBody: String

    var api: String? { form["api"] }
    var method: String? { form["method"] }
}

/// HTTP transport that records every request and answers from a handler.
final class ScriptedTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (RecordedRequest) async throws -> Data

    // Invariant: `requests` is only touched while holding `lock`.
    private let lock = NSLock()
    private var requests: [RecordedRequest] = []
    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var recorded: [RecordedRequest] { lock.withLock { requests } }

    func invalidate() {}

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let body = String(decoding: request.body ?? Data(), as: UTF8.self)
        let recorded = RecordedRequest(url: request.url, headers: request.headers,
                                       form: FixtureTransport.parseForm(request.body ?? Data()), rawBody: body)
        lock.withLock { requests.append(recorded) }
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: try await handler(recorded))
    }

    func download(_ request: HTTPRequest, into fileURL: URL, progress: @escaping TransferProgressHandler) async throws -> DownloadResult {
        let response = try await send(request)
        try response.body.write(to: fileURL)
        return DownloadResult(status: 200, contentType: "application/json", bytesWritten: Int64(response.body.count), expectedLength: nil)
    }

    func upload(_ request: HTTPRequest, body: MultipartBody, progress: @escaping TransferProgressHandler) async throws -> HTTPResponse {
        var fields: [String: String] = [:]
        for (key, value) in body.fields { fields[key] = value }
        let recorded = RecordedRequest(url: request.url, headers: request.headers, form: fields, rawBody: "")
        lock.withLock { requests.append(recorded) }
        return HTTPResponse(status: 200, headers: [:], body: try await handler(recorded))
    }
}

/// A scripted `DSMCalling` for service-level tests: responses are queued per
/// `api.method`, and every call is recorded.
actor ScriptedCaller: DSMCalling {
    var catalog: APICatalog
    private var queues: [String: [Result<JSONValue, DSMError>]] = [:]
    private(set) var calls: [SynologyRequest] = []

    init(catalog: APICatalog = APICatalog.parse(Fixture.payload("api_info_dsm7"))) {
        self.catalog = catalog
    }

    func enqueue(_ key: String, _ result: Result<JSONValue, DSMError>) {
        queues[key, default: []].append(result)
    }

    func enqueue(_ key: String, fixture: String) {
        enqueue(key, .success(Fixture.payload(fixture)))
    }

    func call(_ request: SynologyRequest) async throws -> JSONValue {
        calls.append(request)
        let key = "\(request.api).\(request.method)"
        guard var queue = queues[key], !queue.isEmpty else { return .null }
        let next = queue.removeFirst()
        queues[key] = queue.isEmpty ? [next] : queue // last response repeats
        return try next.get()
    }

    func negotiate(_ api: String, supported: ClosedRange<Int>) async throws -> Int {
        try catalog.negotiate(api, supported: supported)
    }

    func descriptor(for api: String) async -> APIDescriptor? {
        catalog.descriptor(for: api)
    }

    func download(_ request: SynologyRequest, into fileURL: URL, progress: @escaping TransferProgressHandler) async throws -> DownloadResult {
        calls.append(request)
        try Data("thumb".utf8).write(to: fileURL)
        return DownloadResult(status: 200, contentType: "image/jpeg", bytesWritten: 5, expectedLength: 5)
    }

    func upload(_ request: SynologyRequest, file: MultipartBody.FilePart, progress: @escaping TransferProgressHandler) async throws -> JSONValue {
        try await call(request) // records the call once
    }

    func removeAll() { calls.removeAll() }
}

/// Builds a signed-in session pool backed by the deterministic fixture NAS,
/// running the real client, encoder, decoders, and session pool.
struct FixtureConnection {
    let nas: FixtureNAS
    let client: DSMAPIClient
    let pool: SynologySessionPool

    static func make(mode: FixtureMode = .standard, account: String = "admin", password: String = FixtureNAS.password,
                     otp: String? = nil, deviceToken: String? = nil, signIn: Bool = true) async throws -> FixtureConnection {
        let nas = FixtureNAS(mode: mode, latency: .zero)
        let transport = FixtureTransport(nas: nas, pinnedFingerprint: nil)
        let client = DSMAPIClient(endpoint: Endpoint(scheme: "https", host: "studio-nas.local", port: 5001), transport: transport)
        try await client.discover()
        let pool = SynologySessionPool(client: client,
                                       credentials: SessionCredentials(account: account, password: Secret(password), deviceName: "NAS Guy Tests"),
                                       deviceToken: deviceToken)
        if signIn { _ = try await pool.signIn(context: .fileStation, otp: otp, trustDevice: false) }
        return FixtureConnection(nas: nas, client: client, pool: pool)
    }

    var files: FileStationService { FileStationService(caller: pool) }
    var downloads: DownloadStationService { DownloadStationService(caller: pool) }
    var system: SystemInformationService { SystemInformationService(caller: pool) }
}

extension XCTestCase {
    /// Asserts that an async expression throws a specific DSMError.
    func assertThrows<T>(_ expected: DSMError, file: StaticString = #filePath, line: UInt = #line,
                         _ body: () async throws -> T) async {
        do {
            _ = try await body()
            XCTFail("Expected \(expected) but nothing was thrown", file: file, line: line)
        } catch {
            XCTAssertEqual(error.asDSMError, expected, file: file, line: line)
        }
    }

    func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "NASGuyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}

/// Polls a condition until it holds or the timeout expires.
func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping @Sendable () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}
