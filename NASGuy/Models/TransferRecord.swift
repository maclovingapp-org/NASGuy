import Foundation

enum TransferDirection: String, Codable, Sendable {
    case upload
    case download

    var symbol: String {
        switch self {
        case .upload: "arrow.up"
        case .download: "arrow.down"
        }
    }
}

enum TransferState: String, Codable, Sendable {
    case queued
    case running
    case completed
    case failed
    case cancelled

    var isActive: Bool { self == .queued || self == .running }
    var isTerminal: Bool { !isActive }

    var title: String {
        switch self {
        case .queued: "Waiting"
        case .running: "In progress"
        case .completed: "Done"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }
}

/// One file moving between this Mac and the NAS. Persisted to transfer history
/// (without secrets or share links) once it reaches a terminal state.
struct TransferRecord: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    var batchID: UUID?
    var profileID: UUID
    var direction: TransferDirection
    /// Display-only description of where the bytes come from.
    var source: String
    /// Display-only description of where the bytes go.
    var destination: String
    var filename: String
    var totalBytes: Int64?
    var completedBytes: Int64
    var bytesPerSecond: Double?
    var state: TransferState
    var failureTitle: String?
    var failureMessage: String?
    var isRecoverable: Bool
    var createdAt: Date
    var startedAt: Date?
    var completedAt: Date?

    init(id: UUID = UUID(), batchID: UUID? = nil, profileID: UUID, direction: TransferDirection, source: String,
         destination: String, filename: String, totalBytes: Int64?) {
        self.id = id
        self.batchID = batchID
        self.profileID = profileID
        self.direction = direction
        self.source = source
        self.destination = destination
        self.filename = filename
        self.totalBytes = totalBytes
        self.completedBytes = 0
        self.state = .queued
        self.isRecoverable = false
        self.createdAt = .now
    }

    var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return state == .completed ? 1 : nil }
        return min(1, Double(completedBytes) / Double(totalBytes))
    }

    var remainingTime: TimeInterval? {
        guard state == .running, let totalBytes, let bytesPerSecond, bytesPerSecond > 1 else { return nil }
        return Double(max(0, totalBytes - completedBytes)) / bytesPerSecond
    }
}

/// Progress events emitted by the transfer coordinator to the main-actor store.
enum TransferEvent: Sendable {
    case added(TransferRecord)
    case updated(TransferRecord)
    case removed(UUID)
}
