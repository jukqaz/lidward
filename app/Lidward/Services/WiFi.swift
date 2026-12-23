import Foundation

/// When Wi-Fi may be turned off and on once: after the chosen time without a
/// connection, and then again every ten minutes. Sleeping doesn't count.
struct WiFiPolicy {
    private var lostAt: SuspendingClock.Instant?
    private var triedAt: SuspendingClock.Instant?

    mutating func shouldReset(
        after minutes: Int, needed: Bool, connected: Bool, now: SuspendingClock.Instant = .now
    ) -> Bool {
        guard needed, !connected else {
            lostAt = nil
            return false
        }
        let lost = lostAt ?? now
        lostAt = lost
        guard now - lost >= .seconds(minutes * 60), triedAt.map({ now - $0 >= .seconds(600) }) ?? true
        else { return false }
        triedAt = now
        return true
    }
}

/// Turns Wi-Fi off and on. A mark that outlives the app is set first and goes
/// only once Wi-Fi is on again, so that a crash in between can’t leave it off.
final class WiFiReset {
    struct Radio {
        var isOn: () -> Bool?
        var turn: (Bool) throws -> Void
    }

    /// After that, Wi-Fi that is off was more likely turned off by the user.
    static let markLasts: TimeInterval = 3600

    private let radio: Radio
    private let mark: (get: () -> Date?, set: (Date?) -> Void)
    /// This run turned it off, so the time that passed since says nothing.
    private var ours = false

    init(_ radio: Radio, mark: (get: () -> Date?, set: (Date?) -> Void)) { (self.radio, self.mark) = (radio, mark) }

    /// Wi-Fi that somebody else turned off stays off. An error doesn’t prove
    /// that nothing happened, so turnOn follows in any case.
    func turnOff() {
        guard radio.isOn() == true else { return }
        mark.set(Date())
        ours = true
        try? radio.turn(false)
    }

    /// Whether nothing is left to turn on.
    func turnOn(now: Date = Date()) -> Bool {
        guard let since = mark.get() else { return true }
        if ours || abs(now.timeIntervalSince(since)) < Self.markLasts {
            try? radio.turn(true)
            guard radio.isOn() == true else { return false }
        }
        mark.set(nil)
        ours = false
        return true
    }
}
