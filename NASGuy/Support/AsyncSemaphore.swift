import Foundation

/// A cancellation-aware counting semaphore for bounding concurrent async work
/// (thumbnail loads, metadata fetches). Waiters are resumed FIFO.
actor AsyncSemaphore {
    private var available: Int
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(value: Int) {
        precondition(value > 0, "AsyncSemaphore needs at least one permit")
        available = value
    }

    func wait() async throws {
        if available > 0 {
            available -= 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    func signal() {
        if waiters.isEmpty {
            available += 1
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    /// Runs `operation` while holding a permit.
    func withPermit<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        try await wait()
        defer { signal() }
        return try await operation()
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
