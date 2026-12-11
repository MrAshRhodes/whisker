import Foundation

/// How soon to try again after something that should have worked did not, such as the system refusing an event
/// tap while access is granted: the wait doubles after each failure, up to `maximumDelay`, and starts over once an
/// attempt works.
public struct RetryPacing: Equatable, Sendable {
    public static let maximumDelay: TimeInterval = 30

    /// Failures since the last success.
    public private(set) var failures = 0
    private var notBefore: TimeInterval = 0

    public init() {}

    /// Whether the wait since the last failure is over. `now` is seconds on a monotonic clock.
    public func isDue(at now: TimeInterval) -> Bool {
        now >= notBefore
    }

    public mutating func recordFailure(at now: TimeInterval) {
        let delay = min(Self.maximumDelay, TimeInterval(1 << min(failures, 5)))
        failures += 1
        notBefore = now + delay
    }

    public mutating func reset() {
        self = RetryPacing()
    }
}
