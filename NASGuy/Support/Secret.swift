import Foundation

/// Holds a secret (password, OTP) in process memory and zeroes it when wiped
/// or released. It never appears in `description`, logs, or string
/// interpolation.
///
/// `@unchecked Sendable` invariant: the byte buffer is only read or mutated
/// while holding `lock`.
final class Secret: @unchecked Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private var bytes: [UInt8]
    private let lock = NSLock()

    init(_ value: String) {
        bytes = Array(value.utf8)
    }

    init(data: Data) {
        bytes = Array(data)
    }

    deinit {
        wipeUnlocked()
    }

    var isEmpty: Bool {
        lock.withLock { bytes.isEmpty }
    }

    /// Reveals the secret for the duration of `body`.
    func withValue<T>(_ body: (String) throws -> T) rethrows -> T {
        try lock.withLock {
            try body(String(decoding: bytes, as: UTF8.self))
        }
    }

    var data: Data {
        lock.withLock { Data(bytes) }
    }

    func wipe() {
        lock.withLock { wipeUnlocked() }
    }

    private func wipeUnlocked() {
        for index in bytes.indices { bytes[index] = 0 }
        bytes.removeAll()
    }

    var description: String { "<secret>" }
    var debugDescription: String { "<secret>" }
}
