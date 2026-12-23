import Foundation

/// One notification. A newer one of the same kind replaces the older one.
struct Notice: Equatable {
    enum Kind: String, CaseIterable { case state, ending, heat }

    let kind: Kind
    let title: String
    let body: String
}

/// Compares each report with the one before and picks what the user wants to
/// hear about.
struct Notices {
    static let warning: TimeInterval = 5 * 60

    private var last: DaemonStatus?
    /// The end of the timer that needs no warning any more.
    private var warned: Date?

    mutating func next(_ s: DaemonStatus, _ options: Options, now: Date = Date()) -> [Notice] {
        // A silent service says nothing about a change.
        guard s.running else { return [] }
        defer { last = s }
        let soon = s.choice.until.map { $0.timeIntervalSince(now) <= Self.warning } ?? false
        // Nobody needs a warning for five minutes they just chose.
        defer { if soon { warned = s.choice.until } }
        guard let last else { return [] }
        var list: [Notice] = []
        if let pause = s.pause, last.pause == nil, options.notifyPause || options.notifyChange {
            list.append(Notice(kind: .state, title: pause.title, body: pause.note))
        } else if options.notifyChange, s.issue == nil, s.pause == nil, last.holding != s.holding {
            list.append(Notice(kind: .state, title: s.title, body: s.summary))
        }
        if s.heatNotice, !last.heatNotice {
            list.append(
                Notice(
                    kind: .heat, title: tr("덮은 Mac이 뜨거워지고 있습니다", "Your closed Mac is getting hot"),
                    body: tr("과열되면 중지됩니다.", "It pauses if it gets too hot.")))
        }
        if options.notifyEnd, soon, last.choice.until == s.choice.until, warned != s.choice.until {
            list.append(
                Notice(
                    kind: .ending, title: tr("5분 뒤 끝납니다", "Ends in 5 minutes"),
                    body: tr("끝나면 \(s.next)", "Then \(s.next)")))
        }
        return list
    }
}
