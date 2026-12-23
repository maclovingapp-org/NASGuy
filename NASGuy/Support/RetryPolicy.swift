import Foundation

/// Bounded exponential backoff used for reconnecting after a restart, after
/// wake, and for background-task polling. Never used to repeat requests
/// that change something.
struct RetryPolicy: Sendable, Equatable {
    var initialDelay: Duration
    var multiplier: Double
    var maximumDelay: Duration
    var maximumAttempts: Int

    static let restartReconnect = RetryPolicy(initialDelay: .seconds(10), multiplier: 1.6, maximumDelay: .seconds(45), maximumAttempts: 20)
    static let wakeReconnect = RetryPolicy(initialDelay: .seconds(2), multiplier: 2, maximumDelay: .seconds(30), maximumAttempts: 6)
    static let taskPolling = RetryPolicy(initialDelay: .milliseconds(150), multiplier: 1.4, maximumDelay: .seconds(3), maximumAttempts: .max)

    /// Delay before the given attempt (0-based).
    func delay(forAttempt attempt: Int) -> Duration {
        let base = Double(initialDelay.components.seconds) + Double(initialDelay.components.attoseconds) / 1e18
        let cap = Double(maximumDelay.components.seconds) + Double(maximumDelay.components.attoseconds) / 1e18
        let value = min(cap, base * pow(multiplier, Double(max(0, attempt))))
        return .milliseconds(Int64(value * 1000))
    }

    /// All delays for the policy, capped at `maximumAttempts`.
    var schedule: [Duration] {
        (0..<min(maximumAttempts, 64)).map(delay(forAttempt:))
    }
}
