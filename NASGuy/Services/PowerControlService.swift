import Foundation

enum PowerAction: String, Sendable {
    case restart
    case shutdown

    var method: String {
        switch self {
        case .restart: "reboot"
        case .shutdown: "shutdown"
        }
    }
}

/// How a power request ended from NAS Guy's point of view.
enum PowerSubmission: Sendable, Equatable {
    /// DSM confirmed the request.
    case accepted
    /// The connection dropped while the request was in flight — the expected
    /// consequence of a restart or shutdown, not a failure.
    case acceptedWithDisconnect
}

/// Issues restart and shutdown requests exactly once per connection.
///
/// These requests are never retried after an unknown outcome (only after DSM
/// refused an expired session, when nothing ran), and a second submission of the same action is refused until the service is
/// reset (after a reconnect).
actor PowerControlService {
    private let caller: DSMCalling
    private var submitted: Set<PowerAction> = []
    static let api = "SYNO.Core.System"

    init(caller: DSMCalling) {
        self.caller = caller
    }

    enum PowerError: Error, Equatable {
        case alreadySubmitted
    }

    func submit(_ action: PowerAction) async throws -> PowerSubmission {
        guard !submitted.contains(action) else { throw PowerError.alreadySubmitted }
        submitted.insert(action)
        let version = try await caller.negotiate(Self.api, supported: 1...1)
        var request = SynologyRequest(api: Self.api, method: action.method, version: version, context: .core, timeout: 20)
        request.add("force", .bool(false))
        request.add("local", .bool(true))
        if action == .shutdown {
            request.add("firmware_upgrade", .bool(false))
            request.add("cache_check_shutdown", .bool(true))
        }
        Log.system.notice("Submitting \(action.rawValue, privacy: .public) request")
        DiagnosticJournal.note("system", .info, "Power request submitted: \(action.rawValue)")
        do {
            _ = try await caller.call(request)
            return .accepted
        } catch let error as DSMError where error.isConnectivityFailure || error == .nasUnreachable {
            // The NAS went away mid-request: that is what restart/shutdown do.
            return .acceptedWithDisconnect
        } catch {
            // Permission or API errors: the request was rejected. It is still
            // marked submitted for this connection so it cannot be re-sent by
            // accident; the user reconnects to try again deliberately.
            throw error
        }
    }

    var submittedActions: Set<PowerAction> { submitted }
}
