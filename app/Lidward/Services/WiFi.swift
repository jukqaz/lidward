import Foundation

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

final class WiFiReset {
    struct Radio {
        var isOn: () -> Bool?
        var turn: (Bool) throws -> Void
    }

    static let markLasts: TimeInterval = 3600

    private let radio: Radio
    private let mark: (get: () -> Date?, set: (Date?) -> Void)
    private var ours = false

    init(_ radio: Radio, mark: (get: () -> Date?, set: (Date?) -> Void)) { (self.radio, self.mark) = (radio, mark) }

    func turnOff() {
        guard radio.isOn() == true else { return }
        mark.set(Date())
        ours = true
        try? radio.turn(false)
    }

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
