import Foundation

/// What to do when a closed Mac gets hot. Hotter never does less.
enum Heat: String, CaseIterable, Comparable {
    case none, notify, stop

    var title: String {
        switch self {
        case .none: tr("안 함", "Do Nothing")
        case .notify: tr("알리기", "Notify")
        case .stop: tr("중지", "Pause")
        }
    }

    static func < (a: Heat, b: Heat) -> Bool {
        (allCases.firstIndex(of: a) ?? 0) < (allCases.firstIndex(of: b) ?? 0)
    }
}

/// What the user asked the service for. Nothing is on until chosen.
struct Choice: Equatable {
    /// On until then, or without an end.
    var until: Date?
    var unlimited = false
    /// The trigger the service checks itself.
    var onPower = false
    /// Triggers that only the app can check.
    var others = false
    /// Seconds to stay on after the triggers end.
    var linger = 0
    /// The display stays on too.
    var display = true
    var lockOnOpen = false
    /// Seconds the lid has to be closed for that.
    var lockAfter = 0
    var heatWarm = Heat.none
    var heatHot = Heat.none
    /// One level sooner on battery.
    var heatEarly = true
    /// Seconds the heat has to last.
    var heatAfter = 60
    var floor = 20
    /// How long a closed Mac may stay on with battery power; 0 is no limit.
    var closedHours = 4

    static let lingers = [0, 20, 60, 300, 900, 1800]
    static let lockAfters = [0, 60, 300, 900]
    static let heatAfters = [15, 30, 60]
    static let floors = 10...50
    static let hours = [1, 2, 4, 8, 12, 0]

    var manual: Bool { until != nil || unlimited }
    var asksForNotice: Bool { heatWarm == .notify || heatHot == .notify }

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
        flag("others", \.others)
        flag("display", \.display)
        flag("lock_on_open", \.lockOnOpen)
        flag("heat_early", \.heatEarly)
        number("linger_s", \.linger, 0...1800)
        number("lock_after_s", \.lockAfter, 0...3600)
        number("heat_after_s", \.heatAfter, 15...60)
        number("battery_floor", \.floor, floors)
        number("closed_hours", \.closedHours, 0...12)
        c.heatWarm = (report["heat_warm"] as? String).flatMap(Heat.init) ?? .none
        c.heatHot = (report["heat_hot"] as? String).flatMap(Heat.init) ?? .none
        return c
    }

    /// What `lidward set` needs to get here from an earlier choice.
    func arguments(from old: Choice, now: Date = Date()) -> [String] {
        var list: [String] = []
        func add<V: Equatable>(_ name: String, _ path: KeyPath<Choice, V>, _ text: (V) -> String) {
            if self[keyPath: path] != old[keyPath: path] { list += [name, text(self[keyPath: path])] }
        }
        func flag(_ on: Bool) -> String { on ? "on" : "off" }
        func wait(_ seconds: Int) -> String { seconds == 0 ? "off" : "\(seconds)s" }
        if until != old.until || unlimited != old.unlimited {
            let left = until.map { "\(max(60, Int($0.timeIntervalSince(now).rounded())))s" }
            list += ["--for", unlimited ? "forever" : left ?? "off"]
        }
        add("--on-power", \.onPower, flag)
        add("--others", \.others, flag)
        add("--linger", \.linger, wait)
        add("--display", \.display, flag)
        add("--lock-on-open", \.lockOnOpen, flag)
        add("--lock-after", \.lockAfter, wait)
        add("--heat-warm", \.heatWarm, \.rawValue)
        add("--heat-hot", \.heatHot, \.rawValue)
        add("--heat-early", \.heatEarly, flag)
        add("--heat-after", \.heatAfter, String.init)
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
        guard now < deadline, !choice.matches(status.choice) else {
            clear()
            return status
        }
        var s = status
        s.choice = choice
        return s
    }
}
