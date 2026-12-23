import Foundation

/// Produces candidate endpoints for a profile. Resolution never sends
/// credentials; candidates are verified by `ConnectionProber` first.
protocol ConnectionResolving: Sendable {
    func candidates(for profile: NASProfile) async throws -> [ConnectionCandidate]
    /// Candidates worth trying only after every one from `candidates` failed.
    func fallbackCandidates(for profile: NASProfile) async -> [ConnectionCandidate]
}

extension ConnectionResolving {
    func fallbackCandidates(for profile: NASProfile) async -> [ConnectionCandidate] { [] }
}

/// The route chosen for a profile, with the evidence of how it was chosen.
struct ResolvedRoute: Sendable, Equatable {
    var candidate: ConnectionCandidate
    var resolvedAt: Date
    var attemptedCount: Int
}

/// Verifies candidates: bounded-timeout TLS connection plus a DSM-shaped
/// `SYNO.API.Info` response. Candidates are probed group by group in route
/// preference (local → direct remote → relay); within a group they run
/// concurrently and the earliest-listed success wins.
struct ConnectionProber: Sendable {
    let transport: HTTPTransport

    func firstReachable(_ candidates: [ConnectionCandidate]) async throws -> ConnectionCandidate {
        guard !candidates.isEmpty else { throw DSMError.nasUnreachable }
        var failures: [(ConnectionCandidate, DSMError)] = []
        let groups = Dictionary(grouping: candidates, by: \.route).sorted { $0.key.preference < $1.key.preference }
        for (_, group) in groups {
            try Task.checkCancellation()
            let results = await probe(group)
            if let winner = group.first(where: { candidate in results[candidate].map { $0 == nil } ?? false }) {
                return winner
            }
            for candidate in group {
                if let failure = results[candidate] ?? nil { failures.append((candidate, failure)) }
            }
        }
        // Surface a trust decision first: the user can resolve it. Otherwise
        // report the most informative connectivity failure.
        if let trust = failures.first(where: { $0.1.isTrustFailure }) { throw trust.1 }
        if let privacy = failures.first(where: { $0.1 == .localNetworkAccessDenied }) { throw privacy.1 }
        if let offline = failures.first(where: { $0.1 == .offline }) { throw offline.1 }
        if failures.allSatisfy({ $0.1 == .timeout }) { throw DSMError.timeout }
        if let http = failures.first(where: { if case .httpStatus = $0.1 { true } else { false } }) { throw http.1 }
        if let malformed = failures.first(where: { if case .malformedResponse = $0.1 { true } else { false } }) { throw malformed.1 }
        throw DSMError.nasUnreachable
    }

    /// Returns nil for success, or the failure, per candidate.
    private func probe(_ group: [ConnectionCandidate]) async -> [ConnectionCandidate: DSMError?] {
        await withTaskGroup(of: (ConnectionCandidate, DSMError?).self) { taskGroup in
            for candidate in group {
                taskGroup.addTask {
                    do {
                        try await DSMAPIClient.probe(endpoint: candidate.endpoint, transport: transport, timeout: candidate.probeTimeout)
                        return (candidate, nil)
                    } catch {
                        return (candidate, error.asDSMError)
                    }
                }
            }
            var results: [ConnectionCandidate: DSMError?] = [:]
            for await (candidate, failure) in taskGroup {
                results[candidate] = failure
            }
            return results
        }
    }
}

/// Chooses and caches a working route per profile.
///
/// Successful routes are cached briefly (QuickConnect relay addresses and
/// public IPs change) and dropped on network changes or repeated failure.
actor ConnectionRouter {
    private let direct: ConnectionResolving
    private let quickConnect: ConnectionResolving
    private var cache: [UUID: ResolvedRoute] = [:]
    private var failureCounts: [UUID: Int] = [:]
    static let cacheLifetime: TimeInterval = 10 * 60

    init(direct: ConnectionResolving, quickConnect: ConnectionResolving) {
        self.direct = direct
        self.quickConnect = quickConnect
    }

    /// Resolves candidates for `profile` and returns the first that passes
    /// probing. `forceRefresh` bypasses the cache.
    func route(for profile: NASProfile, transport: HTTPTransport, forceRefresh: Bool = false) async throws -> ResolvedRoute {
        if !forceRefresh, let cached = cache[profile.id], Date().timeIntervalSince(cached.resolvedAt) < Self.cacheLifetime {
            // Re-verify cheaply; drop the cache if the cached route stopped answering.
            do {
                try await DSMAPIClient.probe(endpoint: cached.candidate.endpoint, transport: transport, timeout: cached.candidate.probeTimeout)
                return cached
            } catch let error as DSMError where error.isTrustFailure {
                cache[profile.id] = nil
                throw error
            } catch {
                cache[profile.id] = nil
            }
        }
        let resolver = profile.method == .quickConnect ? quickConnect : direct
        let prober = ConnectionProber(transport: transport)
        let candidates: [ConnectionCandidate]
        if !forceRefresh, let last = profile.lastWorkingCandidate {
            // Fast path: the address that answered last time usually still
            // does, and checking it takes one LAN round trip instead of a
            // trip to Synology's directory. The directory lookup runs
            // alongside it and is only awaited if the fast path fails.
            async let resolved = resolver.candidates(for: profile)
            if (try? await DSMAPIClient.probe(endpoint: last.endpoint, transport: transport, timeout: Self.fastPathTimeout)) != nil {
                return remember(last, for: profile, attempted: 1, note: "last working address")
            }
            candidates = try await resolved
        } else {
            candidates = try await resolver.candidates(for: profile)
        }
        guard !candidates.isEmpty else {
            throw profile.method == .quickConnect
                ? DSMError.quickConnectResolutionFailed("QuickConnect didn’t return any way to reach this NAS.")
                : DSMError.nasUnreachable
        }
        do {
            let winner: ConnectionCandidate
            do {
                winner = try await prober.firstReachable(candidates)
            } catch let error as DSMError where !error.isTrustFailure {
                let fallback = await resolver.fallbackCandidates(for: profile)
                guard !fallback.isEmpty, let relay = try? await prober.firstReachable(fallback) else { throw error }
                winner = relay
            }
            return remember(winner, for: profile, attempted: candidates.count, note: winner.source)
        } catch let error as DSMError {
            if profile.method == .quickConnect, error != .localNetworkAccessDenied,
               error.isConnectivityFailure || error == .nasUnreachable {
                throw DSMError.quickConnectResolutionFailed("QuickConnect found this NAS, but none of its addresses responded from this network.")
            }
            throw error
        }
    }

    static let fastPathTimeout: TimeInterval = 2.5

    private func remember(_ winner: ConnectionCandidate, for profile: NASProfile, attempted: Int, note: String) -> ResolvedRoute {
        let route = ResolvedRoute(candidate: winner, resolvedAt: .now, attemptedCount: attempted)
        cache[profile.id] = route
        failureCounts[profile.id] = 0
        DiagnosticJournal.note("connection", .info, "Route chosen: \(winner.route.rawValue) via \(note) (\(attempted) candidates)")
        return route
    }

    /// Records a failure on the cached route; after two, the route is re-resolved.
    func reportFailure(profileID: UUID) {
        let count = (failureCounts[profileID] ?? 0) + 1
        failureCounts[profileID] = count
        if count >= 2 { cache[profileID] = nil }
    }

    func invalidate(profileID: UUID) {
        cache[profileID] = nil
    }

    /// Called when the network path changes (Wi-Fi switch, VPN, sleep/wake).
    func invalidateAll() {
        cache.removeAll()
        failureCounts.removeAll()
    }

    func cachedRoute(for profileID: UUID) -> ResolvedRoute? { cache[profileID] }
}
