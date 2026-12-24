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

    /// Counted as records change: with thousands of transfers, going through all of them for
    /// every progress report kept the app busy.
    private(set) var activeCount = 0
    private(set) var failedCount = 0
    @ObservationIgnored private var activeInBatch: [UUID: Int] = [:]

    var hasActivity: Bool { activeCount > 0 }

    /// Aggregate progress across active transfers with known sizes.
    var overallFraction: Double? {
        activeBytes.total > 0 ? activeBytes.done / activeBytes.total : nil
    }
    private var activeBytes = (done: 0.0, total: 0.0)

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

    func enqueue(_ batch: [TransferJob]) {
        guard !batch.isEmpty else { return }
        Task { await coordinator.enqueue(batch) }
    }

    func cancel(_ id: UUID) { Task { await coordinator.cancel(id) } }

    func retry(_ id: UUID) { Task { await coordinator.retry(id) } }

    func cancelAll(profileID: UUID? = nil) { Task { await coordinator.cancelAll(profileID: profileID) } }

    func clearFinished() { Task { await coordinator.removeFinished() } }

    func setLimit(_ limit: Int) { Task { await coordinator.setLimit(limit) } }

    func clearHistory() {
        historySave?.cancel()
        historySave = nil
        history.removeAll()
        repository.clear()
    }

    // MARK: Events

    private func apply(_ event: TransferEvent) {
        switch event {
        case .added(let record):
            order.append(record.id)
            put(record)
        case .updated(let record):
            let previous = records[record.id]
            if previous == nil { order.append(record.id) }
            put(record)
            if previous?.state.isActive != false, record.state.isTerminal {
                recordHistory(record)
                checkBatchCompletion(record)
            }
        case .removed(let id):
            if let old = records.removeValue(forKey: id) {
                count(old, by: -1)
                removedIDs.insert(id)
            }
            // Clearing removes many at once; the order is tidied when the last of them has gone.
            Task { self.tidyOrder() }
        }
    }

    @ObservationIgnored private var removedIDs: Set<UUID> = []

    private func tidyOrder() {
        guard !removedIDs.isEmpty else { return }
        order.removeAll { removedIDs.contains($0) }
        removedIDs.removeAll()
    }

    private func put(_ record: TransferRecord) {
        if let old = records[record.id] { count(old, by: -1) }
        records[record.id] = record
        count(record, by: 1)
    }

    private func count(_ record: TransferRecord, by amount: Int) {
        if record.state.isActive {
            activeCount += amount
            if let batch = record.batchID { activeInBatch[batch, default: 0] += amount }
            if let total = record.totalBytes, total > 0 {
                activeBytes.total += Double(amount) * Double(total)
                activeBytes.done += Double(amount) * Double(min(record.completedBytes, total))
            }
            if activeCount == 0 { activeBytes = (0, 0) }
        } else if record.state == .failed {
            failedCount += amount
        }
    }

    private func recordHistory(_ record: TransferRecord) {
        if let index = history.lastIndex(where: { $0.id == record.id }) { history.remove(at: index) }
        history.append(record)
        if history.count > TransferHistoryRepository.capacity { history.removeFirst(history.count - TransferHistoryRepository.capacity) }
        guard historySave == nil else { return }
        // Many small files finish within a second: write the list once for all of them.
        historySave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.saveHistory()
        }
    }

    @ObservationIgnored private var historySave: Task<Void, Never>?

    /// Writes history still waiting to be saved. Called before quitting too.
    func saveHistory() {
        guard let waiting = historySave else { return }
        waiting.cancel()
        historySave = nil
        repository.save(history)
    }

    private func checkBatchCompletion(_ record: TransferRecord) {
        guard let batchID = record.batchID else {
            notify(for: [record])
            return
        }
        guard activeInBatch[batchID, default: 0] == 0 else { return }
        activeInBatch[batchID] = nil
        notify(for: records.values.filter { $0.batchID == batchID })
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
