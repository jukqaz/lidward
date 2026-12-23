import Foundation

/// The thermal pressure at which a closed Mac pauses.
enum Heat: Int, CaseIterable {
    case warm = 1
    case hot, over

    var title: String {
        switch self {
        case .warm: tr("따뜻하면 중지", "Pause When Warm")
        case .hot: tr("뜨거우면 중지", "Pause When Hot")
        case .over: tr("과열되면 중지", "Pause When Overheating")
        }
    }
}

/// What closing the lid does while it is on.
enum LidAction: CaseIterable {
    case stay, lock, sleep

    var title: String {
        switch self {
        case .stay: tr("켜 두기", "Stay Awake")
        case .lock: tr("켜 두고, 열 때 잠그기", "Stay Awake, Lock on Opening")
        case .sleep: tr("절전하기", "Sleep")
        }
    }
}

/// What the user asked the service for. Nothing is on until chosen.
struct Choice: Equatable {
    /// On until then, or without an end.
    var until: Date?
    var unlimited = false
    /// Turns on by itself while external power is connected.
    var onPower = false
    /// Stays on with the lid closed, too.
    var awakeClosed = true
    var lockOnOpen = false
    /// The display stays on too.
    var display = true
    var heat = Heat.over
    var floor = 20
    /// How long a closed Mac may stay on with battery power; 0 is no limit.
    var closedHours = 4

    static let floors = 10...50
    static let hours = [1, 2, 4, 8, 12, 0]

    /// Turned on by hand.
    var manual: Bool { until != nil || unlimited }

    var lid: LidAction {
        get { !awakeClosed ? .sleep : lockOnOpen ? .lock : .stay }
        set { (awakeClosed, lockOnOpen) = (newValue != .sleep, newValue == .lock) }
    }

    /// The part of the service's report about it. Anything unreadable is the default.
    static func read(_ report: [String: Any]) -> Choice {
        var c = Choice()
        func flag(_ key: String, _ path: WritableKeyPath<Choice, Bool>) {
            if let value = report[key] as? Bool { c[keyPath: path] = value }
        }
        func number(_ key: String, _ path: WritableKeyPath<Choice, Int>, _ range: ClosedRange<Int>) {
            if let value = report[key] as? Int, range.contains(value) { c[keyPath: path] = value }
        }
        c.until = (report["until"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        flag("unlimited", \.unlimited)
        flag("on_power", \.onPower)
        flag("awake_closed", \.awakeClosed)
        flag("lock_on_open", \.lockOnOpen)
        flag("display", \.display)
        number("battery_floor", \.floor, floors)
        number("closed_hours", \.closedHours, 0...12)
        c.heat = (report["heat_stop"] as? Int).flatMap(Heat.init) ?? .over
        return c
    }

    /// What `lidward set` needs to get here from an earlier choice.
    func arguments(from old: Choice, now: Date = Date()) -> [String] {
        var list: [String] = []
        func add<V: Equatable>(_ name: String, _ path: KeyPath<Choice, V>, _ text: (V) -> String) {
            if self[keyPath: path] != old[keyPath: path] { list += [name, text(self[keyPath: path])] }
        }
        func flag(_ on: Bool) -> String { on ? "on" : "off" }
        if until != old.until || unlimited != old.unlimited {
            let left = until.map { "\(max(60, Int($0.timeIntervalSince(now).rounded())))s" }
            list += ["--for", unlimited ? "forever" : left ?? "off"]
        }
        add("--on-power", \.onPower, flag)
        add("--awake-closed", \.awakeClosed, flag)
        add("--lock-on-open", \.lockOnOpen, flag)
        add("--display", \.display, flag)
        add("--heat-stop", \.heat) { "\($0.rawValue)" }
        add("--floor", \.floor, String.init)
        add("--closed-hours", \.closedHours, String.init)
        return list
    }

    /// The service may round the end of a timer.
    func matches(_ other: Choice) -> Bool {
        let gap = (until?.timeIntervalSince1970 ?? 0) - (other.until?.timeIntervalSince1970 ?? 0)
        var (a, b) = (self, other)
        (a.until, b.until) = (nil, nil)
        return a == b && abs(gap) < 10
    }
}

/// Shows a choice at once instead of a second later. Whether the Mac is really
/// kept awake always comes from the service.
struct PendingChoice {
    private var wanted: (choice: Choice, muted: Bool)?
    private var deadline = ContinuousClock.now

    mutating func set(_ choice: Choice, muted: Bool = false, now: ContinuousClock.Instant = .now) {
        wanted = (choice, muted)
        deadline = now.advanced(by: .seconds(5))
    }

    mutating func clear() { wanted = nil }

    /// The status with the choice on top, until the service reports the same
    /// or takes too long.
    mutating func shown(over status: DaemonStatus, now: ContinuousClock.Instant = .now) -> DaemonStatus {
        guard let wanted else { return status }
        guard now < deadline, !(wanted.choice.matches(status.choice) && wanted.muted == status.powerMuted) else {
            clear()
            return status
        }
        var s = status
        (s.choice, s.powerMuted) = wanted
        return s
    }
}
