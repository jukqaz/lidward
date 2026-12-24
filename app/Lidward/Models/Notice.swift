import Foundation

/// One notification. A newer one of the same kind replaces the older one.
struct Notice: Equatable {
    enum Kind: String, CaseIterable { case paused, ending, heat }

    let kind: Kind
    let title: String
    let body: String
}

/// Compares each report with the one before and picks what the user wants to
/// hear about.
struct Notices {
    private var last: DaemonStatus?
    /// The end of the timer that needs no warning any more, unless the user
    /// wants one later than those minutes before it.
    private var warned: (until: Date, before: Int)?
    /// The user knows that a closed Mac is this hot.
    private var warm = false

    mutating func next(_ s: DaemonStatus, _ options: Options, now: Date = Date()) -> [Notice] {
        // A silent service says nothing about a change.
        guard s.running else { return [] }
        defer { last = s }
        let alerts = options.alerts
        let left = s.choice.until.map { max(1, Int(($0.timeIntervalSince(now) / 60).rounded(.up))) }
        // A paused time kept nothing on that could end.
        let soon = s.pause == nil && left.map { $0 <= alerts.ending } ?? false
        // Nobody needs a warning for five minutes they just chose.
        defer { if soon, let until = s.choice.until { warned = (until, alerts.ending) } }
        let warmer = isWarmer(s, alerts.heat)
        guard let last else { return [] }
        var list: [Notice] = []
        if alerts.paused, let pause = s.pause, last.pause == nil {
            list.append(Notice(kind: .paused, title: pause.title, body: pause.note))
        }
        if warmer, let celsius = s.celsius {
            list.append(
                Notice(
                    kind: .heat, title: tr("닫은 Mac의 배터리 \(celsius)°C", "Battery at \(celsius)°C with the lid closed"),
                    body: tr("\(s.heatLimit)°C가 되면 중지합니다.", "It pauses at \(s.heatLimit)°C.")))
        }
        let known = warned.map { $0.until == s.choice.until && $0.before <= alerts.ending } ?? false
        if let left, soon, !known, last.choice.until == s.choice.until, let next = s.next(options.ending) {
            let title =
                switch next {
                case .nothing: tr("\(left)분 뒤 꺼집니다", "Turns off in \(left) min")
                case .screen: tr("\(left)분 뒤 화면이 꺼집니다", "The screen turns off in \(left) min")
                case .sleep: tr("\(left)분 뒤 절전됩니다", "Your Mac sleeps in \(left) min")
                }
            list.append(
                Notice(
                    kind: .ending, title: title,
                    body: tr("더 쓰려면 켜 둘 시간을 다시 고르세요.", "To keep it on, choose a time again.")))
        }
        return list
    }

    /// Once, until it has cooled down again. A missing reading is no news, and
    /// a service before 0.10 doesn’t stop at a temperature.
    private mutating func isWarmer(_ s: DaemonStatus, _ before: Int) -> Bool {
        guard before > 0, s.lidClosed != false, !s.needsServiceUpdate else {
            warm = false
            return false
        }
        guard s.lidClosed == true, let celsius = s.celsius else { return false }
        let known = warm
        warm = celsius >= s.heatLimit - before - (known ? Choice.cooled : 0) && (known || s.holding)
        return warm && !known
    }
}

/// Notices that the chosen time ran out by itself, just now, and nothing else
/// keeps the Mac on. The service looks after a closed one, unless an external
/// display keeps that in use.
struct TimeUp {
    private var until: Date?

    mutating func happened(_ s: DaemonStatus, now: Date = Date()) -> Bool {
        guard s.running else { return false }
        if s.choice.until != nil {
            // A paused timer kept nothing on.
            until = s.holding ? s.choice.until : nil
            return false
        }
        // The report that the hold is over may come a moment later.
        guard let until, now.timeIntervalSince(until) < 60, !s.wanted else {
            self.until = nil
            return false
        }
        guard now >= until, !s.holding, s.sleepDisabled == false else {
            if now < until.addingTimeInterval(-10) { self.until = nil }
            return false
        }
        self.until = nil
        return s.lidClosed != nil && !s.sleepsAtOnce
    }
}
