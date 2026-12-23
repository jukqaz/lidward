import Foundation

/// One notification. A newer one of the same kind replaces the older one.
struct Notice: Equatable {
    enum Kind: String, CaseIterable { case state, ending, heat, long }

    let kind: Kind
    let title: String
    let body: String
}

/// Compares each report with the one before and picks what the user wants to
/// hear about.
struct Notices {
    static let warning: TimeInterval = 5 * 60
    static let long: TimeInterval = 8 * 3600

    private var last: DaemonStatus?
    /// The end of the timer that needs no warning any more.
    private var warned: Date?
    /// Since when it has been on without an end, until the user was told.
    private var endless: Date?

    mutating func next(_ s: DaemonStatus, _ options: Options, now: Date = Date()) -> [Notice] {
        // A silent service says nothing about a change.
        guard s.running else { return [] }
        defer { last = s }
        let soon = s.choice.until.map { $0.timeIntervalSince(now) <= Self.warning } ?? false
        // Nobody needs a warning for five minutes they just chose.
        defer { if soon { warned = s.choice.until } }
        let forgotten = isForgotten(s, now)
        guard let last, options.notices != .never else { return [] }
        var list: [Notice] = []
        if let pause = s.pause, last.pause == nil {
            list.append(Notice(kind: .state, title: pause.title, body: pause.note))
        } else if options.notices == .all, s.issue == nil, s.pause == nil, last.holding != s.holding {
            list.append(Notice(kind: .state, title: s.title, body: s.summary))
        }
        if s.heatNotice, !last.heatNotice {
            list.append(
                Notice(
                    kind: .heat, title: tr("닫은 Mac이 뜨거워지고 있습니다", "Your closed Mac is getting hot"),
                    body: tr("더 뜨거워지면 중지됩니다.", "It pauses if it gets any hotter.")))
        }
        if soon, last.choice.until == s.choice.until, warned != s.choice.until, let next = s.next(options.ending) {
            let title =
                switch next {
                case .nothing: tr("5분 뒤 꺼집니다", "Turns off in 5 minutes")
                case .screen: tr("5분 뒤 화면이 꺼집니다", "The screen turns off in 5 minutes")
                case .sleep: tr("5분 뒤 절전됩니다", "Your Mac sleeps in 5 minutes")
                }
            list.append(
                Notice(
                    kind: .ending, title: title,
                    body: tr("더 쓰려면 켜 둘 시간을 다시 고르세요.", "To keep it on, choose a time again.")))
        }
        if forgotten {
            list.append(
                Notice(
                    kind: .long, title: tr("8시간째 켜져 있습니다", "On for 8 hours"),
                    body: tr("필요 없으면 끄세요.", "Turn it off if you no longer need it.")))
        }
        return list
    }

    private mutating func isForgotten(_ s: DaemonStatus, _ now: Date) -> Bool {
        guard s.holding, s.choice.unlimited else {
            endless = nil
            return false
        }
        let since = endless ?? now
        let due = now.timeIntervalSince(since) >= Self.long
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
