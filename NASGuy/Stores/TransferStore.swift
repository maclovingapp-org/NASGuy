import Foundation
import Observation

/// Main-actor mirror of the transfer coordinator for the UI, plus persisted
/// history. Updates arrive per record, so one progressing transfer only
/// invalidates its own row.
@MainActor
@Observable
final class TransferStore {
    let coordinator: TransferCoordinator
    @ObservationIgnored private let repository: TransferHistoryRepository
    @ObservationIgnored private var listener: Task<Void, Never>?

    private(set) var records: [UUID: TransferRecord] = [:]
    private(set) var order: [UUID] = []
    private(set) var history: [TransferRecord]

    /// Called when a batch of uploads into a remote folder finishes, so the
    /// file browser can refresh only the affected directory.
    @ObservationIgnored var onUploadsFinished: ((_ remoteFolder: String, _ failures: Int, _ total: Int) -> Void)?
    @ObservationIgnored var onDownloadsFinished: ((_ failures: Int, _ total: Int) -> Void)?

    init(coordinator: TransferCoordinator, repository: TransferHistoryRepository) {
        self.coordinator = coordinator
        self.repository = repository
        self.history = repository.load()
        listener = Task { [weak self, events = coordinator.events] in
            for await event in events {
                self?.apply(event)
            }
        }
    }

    // MARK: Derived state

    var visible: [TransferRecord] { order.compactMap { records[$0] } }

    var active: [TransferRecord] { visible.filter { $0.state.isActive } }

    var activeCount: Int { records.values.lazy.filter { $0.state.isActive }.count }

    var hasActivity: Bool { activeCount > 0 }

    var failedCount: Int { records.values.lazy.filter { $0.state == .failed }.count }

    /// Aggregate progress across active transfers with known sizes.
    var overallFraction: Double? {
        let sized = records.values.filter { $0.state.isActive && ($0.totalBytes ?? 0) > 0 }
        guard !sized.isEmpty else { return nil }
        let total = sized.reduce(Int64(0)) { $0 + ($1.totalBytes ?? 0) }
        let done = sized.reduce(Int64(0)) { $0 + min($1.completedBytes, $1.totalBytes ?? 0) }
        return total > 0 ? Double(done) / Double(total) : nil
    }

    var aggregateSpeed: Double {
        records.values.filter { $0.state == .running }.compactMap(\.bytesPerSecond).reduce(0, +)
    }

    var summary: String {
        let count = activeCount
        if count == 0 {
            let failed = failedCount
            return failed > 0 ? "\(failed) transfer\(failed == 1 ? "" : "s") failed" : "No active transfers"
        }
        let uploads = records.values.filter { $0.state.isActive && $0.direction == .upload }.count
        let downloads = count - uploads
        var parts: [String] = []
        if uploads > 0 { parts.append("\(uploads) uploading") }
        if downloads > 0 { parts.append("\(downloads) downloading") }
        return parts.joined(separator: ", ")
    }

    // MARK: Actions

    func enqueue(_ record: TransferRecord, work: @escaping TransferCoordinator.Work) {
        Task { await coordinator.enqueue(record, work: work) }
    }

    func cancel(_ id: UUID) { Task { await coordinator.cancel(id) } }

    func retry(_ id: UUID) { Task { await coordinator.retry(id) } }

    func cancelAll(profileID: UUID? = nil) { Task { await coordinator.cancelAll(profileID: profileID) } }

    func clearFinished() { Task { await coordinator.removeFinished() } }

    func setLimit(_ limit: Int) { Task { await coordinator.setLimit(limit) } }

    func clearHistory() {
        history.removeAll()
        repository.clear()
    }

    // MARK: Events

    private func apply(_ event: TransferEvent) {
        switch event {
        case .added(let record):
            records[record.id] = record
            order.append(record.id)
        case .updated(let record):
            let previous = records[record.id]
            records[record.id] = record
            if !order.contains(record.id) { order.append(record.id) }
            if previous?.state.isActive != false, record.state.isTerminal {
                recordHistory(record)
                checkBatchCompletion(record)
            }
        case .removed(let id):
            records[id] = nil
            order.removeAll { $0 == id }
        }
    }

    private func recordHistory(_ record: TransferRecord) {
        history.removeAll { $0.id == record.id }
        history.append(record)
        if history.count > TransferHistoryRepository.capacity { history.removeFirst(history.count - TransferHistoryRepository.capacity) }
        repository.save(history)
    }

    private func checkBatchCompletion(_ record: TransferRecord) {
        guard let batchID = record.batchID else {
            notify(for: [record])
            return
        }
        let batch = records.values.filter { $0.batchID == batchID }
        guard batch.allSatisfy({ $0.state.isTerminal }) else { return }
        notify(for: batch)
    }

    private func notify(for batch: [TransferRecord]) {
        let failures = batch.filter { $0.state == .failed }.count
        if let upload = batch.first(where: { $0.direction == .upload }) {
            onUploadsFinished?(upload.destination, failures, batch.count)
        } else {
            onDownloadsFinished?(failures, batch.count)
        }
    }
}
