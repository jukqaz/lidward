import Foundation

/// One notification. A newer one of the same kind replaces the older one.
struct Notice: Equatable {
    enum Kind: String, CaseIterable { case paused, ending, heat, long }

    let kind: Kind
    let title: String
    let body: String
}

/// Compares each report with the one before and picks what the user wants to
/// hear about.
struct Notices {
    private var last: DaemonStatus?
    /// The end of the timer that needs no warning any more.
    private var warned: Date?
    /// Since when it has been on without an end, until the user was told.
    private var endless: Date?
    /// The user knows that a closed Mac is this hot.
    private var warm = false

    mutating func next(_ s: DaemonStatus, _ options: Options, now: Date = Date()) -> [Notice] {
        // A silent service says nothing about a change.
        guard s.running else { return [] }
        defer { last = s }
        let alerts = options.alerts
        let soon = s.choice.until.map { $0.timeIntervalSince(now) <= Double(alerts.ending * 60) } ?? false
        // Nobody needs a warning for five minutes they just chose.
        defer { if soon { warned = s.choice.until } }
        let forgotten = isForgotten(s, alerts.long, now)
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
        if alerts.ending > 0, soon, last.choice.until == s.choice.until, warned != s.choice.until,
            let next = s.next(options.ending)
        {
            let title =
                switch next {
                case .nothing: tr("\(alerts.ending)분 뒤 꺼집니다", "Turns off in \(alerts.ending) min")
                case .screen: tr("\(alerts.ending)분 뒤 화면이 꺼집니다", "The screen turns off in \(alerts.ending) min")
                case .sleep: tr("\(alerts.ending)분 뒤 절전됩니다", "Your Mac sleeps in \(alerts.ending) min")
                }
            list.append(
                Notice(
                    kind: .ending, title: title,
                    body: tr("더 쓰려면 켜 둘 시간을 다시 고르세요.", "To keep it on, choose a time again.")))
        }
        if forgotten {
            list.append(
                Notice(
                    kind: .long, title: tr("\(alerts.long)시간째 켜져 있습니다", "On for \(alerts.long) hours"),
                    body: tr("필요 없으면 끄세요.", "Turn it off if you no longer need it.")))
        }
        return list
    }

    /// Once, until it has cooled down again.
    private mutating func isWarmer(_ s: DaemonStatus, _ before: Int) -> Bool {
        guard before > 0, s.holding, s.lidClosed == true, let celsius = s.celsius else {
            warm = false
            return false
        }
        let known = warm
        warm = celsius >= s.heatLimit - before - (known ? Choice.cooled : 0)
        return warm && !known
    }

    private mutating func isForgotten(_ s: DaemonStatus, _ hours: Int, _ now: Date) -> Bool {
        guard hours > 0, s.holding, s.choice.unlimited else {
            endless = nil
            return false
        }
        let since = endless ?? now
        let due = now.timeIntervalSince(since) >= Double(hours * 3600)
        // Once is enough.
        endless = due ? .distantFuture : since
        return due
    }
}

/// Notices that the chosen time ran out by itself, just now, with the lid open
/// and nothing else to keep the Mac on. The service looks after a closed one.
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
        return s.lidClosed == false
    }
}
