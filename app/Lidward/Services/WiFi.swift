/// When Wi-Fi may be turned off and on once. Sleeping doesn't count.
struct WiFiPolicy {
    static let patience = Duration.seconds(180)
    static let pause = Duration.seconds(600)

    private var lostAt: SuspendingClock.Instant?
    private var triedAt: SuspendingClock.Instant?

    mutating func shouldReset(needed: Bool, connected: Bool, now: SuspendingClock.Instant = .now) -> Bool {
        guard needed, !connected else {
            lostAt = nil
            return false
        }
        let lost = lostAt ?? now
        lostAt = lost
        guard now - lost >= Self.patience, triedAt.map({ now - $0 >= Self.pause }) ?? true else { return false }
        triedAt = now
        return true
    }
}

/// Turns Wi-Fi off and on. A mark that outlives the app is set first and goes
/// only once Wi-Fi is on again, so that nothing can leave it off.
final class WiFiReset {
    struct Radio {
        var isOn: () -> Bool?
        var turn: (Bool) throws -> Void
    }

    private let radio: Radio
    private let mark: (get: () -> Bool, set: (Bool) -> Void)

    init(_ radio: Radio, mark: (get: () -> Bool, set: (Bool) -> Void)) { (self.radio, self.mark) = (radio, mark) }

    /// Whether Wi-Fi is off now and has to be turned on. Wi-Fi that somebody
    /// else turned off stays off.
    func turnOff() -> Bool {
        guard !mark.get(), radio.isOn() == true else { return mark.get() }
        mark.set(true)
        do { try radio.turn(false) } catch {
            // macOS can require an administrator for this.
            if radio.isOn() == true { mark.set(false) }
        }
        return mark.get()
    }

    /// Whether nothing is left to turn on.
    func turnOn() -> Bool {
        guard mark.get() else { return true }
        try? radio.turn(true)
        if radio.isOn() == true { mark.set(false) }
        return !mark.get()
    }
}
