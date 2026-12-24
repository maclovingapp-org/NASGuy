import Foundation
import os

/// Reports progress from arbitrary threads to the coordinator, throttled so
/// a fast transfer doesn't flood the actor or the UI.
final class TransferProgressReporter: Sendable {
    let id: UUID
    // Strong reference: the reporter lives only as long as its job's task.
    private let coordinator: TransferCoordinator
    private let lastSent = OSAllocatedUnfairLock(initialState: Date.distantPast)

    init(id: UUID, coordinator: TransferCoordinator) {
        self.id = id
        self.coordinator = coordinator
    }

    func report(completed: Int64, total: Int64?, force: Bool = false) {
        let now = Date()
        let shouldSend = lastSent.withLock { last -> Bool in
            guard force || now.timeIntervalSince(last) >= 0.25 else { return false }
            last = now
            return true
        }
        guard shouldSend else { return }
        Task { [coordinator, id] in await coordinator.progress(id: id, completed: completed, total: total, at: now) }
    }

    var handler: TransferProgressHandler {
        { [self] completed, total in report(completed: completed, total: total) }
    }
}

/// A transfer and the work that carries it out.
struct TransferJob: Sendable {
    var record: TransferRecord
    var work: TransferCoordinator.Work
}

/// Queues and runs file transfers with a bounded number in flight.
///
/// Each transfer has a stable ID, direction, source, destination, byte
/// counts, speed, state, recoverable error, and timestamps. Work closures
/// stream data (never loading whole files into memory) and are cancellable.
/// Failed transfers can be retried by the user; nothing is retried
/// automatically.
actor TransferCoordinator {
    typealias Work = @Sendable (TransferProgressReporter) async throws -> Void

    private struct Job {
        var record: TransferRecord
        let work: Work
        var task: Task<Void, Never>?
        var lastBytes: Int64 = 0
        var lastSample: Date?
    }

    private var jobs: [UUID: Job] = [:]
    private var queue: [UUID] = []
    private var running: Set<UUID> = []
    private(set) var limit: Int

    nonisolated let events: AsyncStream<TransferEvent>
    private let continuation: AsyncStream<TransferEvent>.Continuation

    static let limitRange = 1...6

    init(limit: Int = 3) {
        self.limit = min(max(limit, Self.limitRange.lowerBound), Self.limitRange.upperBound)
        (events, continuation) = AsyncStream<TransferEvent>.makeStream(bufferingPolicy: .unbounded)
    }

    deinit {
        continuation.finish()
    }

    // MARK: Queue

    func enqueue(_ record: TransferRecord, work: @escaping Work) {
        var record = record
        record.state = .queued
        jobs[record.id] = Job(record: record, work: work)
        queue.append(record.id)
        continuation.yield(.added(record))
        pump()
    }

    /// Adds everything first and starts afterwards, so a batch isn't taken for
    /// finished while its later files are still being added.
    func enqueue(_ batch: [TransferJob]) {
        for item in batch {
            var record = item.record
            record.state = .queued
            jobs[record.id] = Job(record: record, work: item.work)
            queue.append(record.id)
            continuation.yield(.added(record))
        }
        pump()
    }

    func setLimit(_ newLimit: Int) {
        limit = min(max(newLimit, Self.limitRange.lowerBound), Self.limitRange.upperBound)
        pump()
    }

    func cancel(_ id: UUID) {
        guard var job = jobs[id], job.record.state.isActive else { return }
        if let index = queue.firstIndex(of: id) {
            queue.remove(at: index)
            job.record.state = .cancelled
            job.record.completedAt = .now
            job.record.bytesPerSecond = nil
            jobs[id] = job
            continuation.yield(.updated(job.record))
        } else {
            job.task?.cancel()
        }
    }

    /// Cancels every active transfer (used when signing out or switching NAS).
    func cancelAll(profileID: UUID? = nil) {
        for (id, job) in jobs where job.record.state.isActive && (profileID == nil || job.record.profileID == profileID) {
            cancel(id)
        }
    }

    /// Re-runs a failed or cancelled transfer at the user's request.
    func retry(_ id: UUID) {
        guard var job = jobs[id], job.record.state == .failed || job.record.state == .cancelled else { return }
        job.record.state = .queued
        job.record.completedBytes = 0
        job.record.failureTitle = nil
        job.record.failureMessage = nil
        job.record.completedAt = nil
        job.record.bytesPerSecond = nil
        job.lastBytes = 0
        job.lastSample = nil
        jobs[id] = job
        queue.append(id)
        continuation.yield(.updated(job.record))
        pump()
    }

    /// Removes finished records from memory (history keeps its own copy).
    func removeFinished() {
        for (id, job) in jobs where job.record.state.isTerminal {
            jobs[id] = nil
            continuation.yield(.removed(id))
        }
    }

    func record(_ id: UUID) -> TransferRecord? { jobs[id]?.record }

    var activeCount: Int { jobs.values.filter { $0.record.state.isActive }.count }

    var runningCount: Int { running.count }

    // MARK: Execution

    private func pump() {
        // Removed from the front together: one at a time is slow for a queue of thousands.
        var taken = 0
        defer { queue.removeFirst(taken) }
        while running.count < limit, taken < queue.count {
            let id = queue[taken]
            taken += 1
            guard var job = jobs[id] else { continue }
            running.insert(id)
            job.record.state = .running
            job.record.startedAt = .now
            let reporter = TransferProgressReporter(id: id, coordinator: self)
            let work = job.work
            job.task = Task { [weak self] in
                let outcome: Result<Void, DSMError>
                do {
                    try await work(reporter)
                    outcome = .success(())
                } catch {
                    outcome = .failure(error.asDSMError)
                }
                await self?.finish(id: id, outcome: outcome)
            }
            jobs[id] = job
            continuation.yield(.updated(job.record))
        }
    }

    fileprivate func progress(id: UUID, completed: Int64, total: Int64?, at date: Date) {
        guard var job = jobs[id], job.record.state == .running else { return }
        job.record.completedBytes = completed
        if let total, total > 0 { job.record.totalBytes = total }
        if let last = job.lastSample {
            let elapsed = date.timeIntervalSince(last)
            if elapsed > 0.05 {
                let instant = Double(max(0, completed - job.lastBytes)) / elapsed
                // Exponentially weighted so the displayed speed is steady.
                job.record.bytesPerSecond = job.record.bytesPerSecond.map { $0 * 0.7 + instant * 0.3 } ?? instant
                job.lastBytes = completed
                job.lastSample = date
            }
        } else {
            job.lastBytes = completed
            job.lastSample = date
        }
        jobs[id] = job
        continuation.yield(.updated(job.record))
    }

    private func finish(id: UUID, outcome: Result<Void, DSMError>) {
        running.remove(id)
        guard var job = jobs[id] else { pump(); return }
        job.record.completedAt = .now
        job.record.bytesPerSecond = nil
        job.task = nil
        switch outcome {
        case .success:
            job.record.state = .completed
            if let total = job.record.totalBytes { job.record.completedBytes = total }
        case .failure(let error) where error.isCancellation:
            job.record.state = .cancelled
        case .failure(let error):
            job.record.state = .failed
            job.record.failureTitle = error.presentation.title
            job.record.failureMessage = error.presentation.message
            job.record.isRecoverable = !(error == .unsafeRemotePath || error == .localFileUnreadable(name: job.record.filename))
            Log.transfers.error("Transfer failed: \(error.presentation.title, privacy: .public)")
        }
        jobs[id] = job
        continuation.yield(.updated(job.record))
        pump()
    }
}

/// Builders for the streaming work closures the coordinator runs.
enum TransferJobs {
    /// Downloads one remote file into `folder` (whose security scope the
    /// caller keeps open). Bytes stream into a hidden partial file that is
    /// fsynced and atomically renamed into place.
    static func download(files: FileStationService, remotePath: String, localURL finalURL: URL,
                         conflict: ConflictResolution) -> TransferCoordinator.Work {
        { reporter in
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: finalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let partialURL = PartialFiles.claim(for: finalURL)
            defer { PartialFiles.release(partialURL) }
            try? fileManager.removeItem(at: partialURL)
            do {
                _ = try await files.download(path: remotePath, into: partialURL, progress: reporter.handler)
                try Task.checkCancellation()
                try commit(partialURL: partialURL, finalURL: finalURL, conflict: conflict)
                let size = (try? fileManager.attributesOfItem(atPath: finalURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                reporter.report(completed: size, total: size, force: true)
            } catch {
                // Cancelled or failed transfers don't leave partial files behind.
                try? fileManager.removeItem(at: partialURL)
                throw error
            }
        }
    }

    /// Moves the verified partial file into place. The partial file was
    /// already fsynced by the transport when the stream closed.
    static func commit(partialURL: URL, finalURL: URL, conflict: ConflictResolution) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: finalURL.path) {
            switch conflict {
            case .replace:
                _ = try fileManager.replaceItemAt(finalURL, withItemAt: partialURL, backupItemName: nil, options: [])
                return
            case .keepBoth:
                try fileManager.moveItem(at: partialURL, to: FilenameSanitizer.uniqueURL(finalURL))
                return
            case .skip:
                try? fileManager.removeItem(at: partialURL)
                return
            }
        }
        do {
            try fileManager.moveItem(at: partialURL, to: finalURL)
        } catch CocoaError.fileWriteFileExists {
            // Appeared between the check and the move: never overwrite silently.
            try fileManager.moveItem(at: partialURL, to: FilenameSanitizer.uniqueURL(finalURL))
        }
    }

    /// Uploads one local file (the caller holds its security scope).
    static func upload(files: FileStationService, localURL: URL, remoteFolder: String, remoteName: String,
                       conflict: ConflictResolution?, preserveModificationDate: Bool) -> TransferCoordinator.Work {
        { reporter in
            guard FileManager.default.isReadableFile(atPath: localURL.path),
                  let handle = try? FileHandle(forReadingFrom: localURL) else {
                throw DSMError.localFileUnreadable(name: localURL.lastPathComponent)
            }
            try? handle.close()
            let modified = preserveModificationDate
                ? (try? localURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) : nil
            try await files.upload(fileURL: localURL, remoteName: remoteName, to: remoteFolder, conflict: conflict,
                                   modificationDate: modified, progress: reporter.handler)
            let size = (try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            reporter.report(completed: size, total: size, force: true)
        }
    }
}
