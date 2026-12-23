import Foundation

/// What the user asked for: the lasting mode, a timer, when to pause and whether to lock.
struct Choice: Equatable {
    var mode: KeepMode
    var until: Date?
    var floor: Int
    var closedHours: Int
    var lockOnOpen: Bool

    init(_ s: DaemonStatus) {
        (mode, until, floor, closedHours, lockOnOpen) = (s.mode, s.until, s.floor, s.closedHours, s.lockOnOpen)
    }

    func applied(to status: DaemonStatus) -> DaemonStatus {
        var s = status
        (s.mode, s.until, s.floor, s.closedHours, s.lockOnOpen) = (mode, until, floor, closedHours, lockOnOpen)
        return s
    }

    func matches(_ s: DaemonStatus) -> Bool {
        let gap = (until?.timeIntervalSince1970 ?? 0) - (s.until?.timeIntervalSince1970 ?? 0)
        return mode == s.mode && floor == s.floor && closedHours == s.closedHours && lockOnOpen == s.lockOnOpen
            && abs(gap) < 10
    }
}

/// Shows a choice at once instead of a second later. Whether the Mac is really
/// kept awake always comes from the service.
struct PendingChoice {
    private var choice: Choice?
    private var deadline = ContinuousClock.now

    mutating func set(_ choice: Choice, now: ContinuousClock.Instant = .now) {
        self.choice = choice
        deadline = now.advanced(by: .seconds(5))
    }

    mutating func clear() { choice = nil }

    /// The status with the choice on top, until the service reports the same
    /// or takes too long.
    mutating func shown(over status: DaemonStatus, now: ContinuousClock.Instant = .now) -> DaemonStatus {
        guard let choice else { return status }
        guard now < deadline, !choice.matches(status) else {
            clear()
            return status
        }
        return choice.applied(to: status)
    }
}
