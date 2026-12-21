import Foundation

/// Ensures Flickr REST calls respect a minimum interval after an optional free burst.
/// Reserves the next slot before sleeping so concurrent callers cannot race (actor reentrancy).
public actor RateLimiter {
    public static let shared = RateLimiter(minimumInterval: 60)

    private var minimumInterval: TimeInterval
    private var freeCallAllowance: Int
    private var callsCompleted: Int = 0
    private var nextAllowedAt: Date = .distantPast

    public init(minimumInterval: TimeInterval = 60, freeCallAllowance: Int = 0) {
        self.minimumInterval = minimumInterval
        self.freeCallAllowance = max(0, freeCallAllowance)
    }

    public func configure(minimumInterval: TimeInterval, freeCallAllowance: Int) {
        self.minimumInterval = minimumInterval
        self.freeCallAllowance = max(0, freeCallAllowance)
    }

    public func waitIfNeeded() async {
        if callsCompleted < freeCallAllowance {
            callsCompleted += 1
            return
        }

        let now = Date()
        let slot = max(nextAllowedAt, now)
        // Reserve before await so overlapping callers get sequential slots.
        nextAllowedAt = slot.addingTimeInterval(minimumInterval)
        callsCompleted += 1
        let delay = slot.timeIntervalSince(now)
        if delay > 0 {
            let ns = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
        }
    }

    public func secondsUntilNextAllowed() -> TimeInterval {
        if callsCompleted < freeCallAllowance { return 0 }
        return max(0, nextAllowedAt.timeIntervalSinceNow)
    }

    public func callsUsed() -> Int { callsCompleted }

    public func freeCallsRemaining() -> Int {
        max(0, freeCallAllowance - callsCompleted)
    }

    public func reset() {
        nextAllowedAt = .distantPast
        callsCompleted = 0
    }
}
