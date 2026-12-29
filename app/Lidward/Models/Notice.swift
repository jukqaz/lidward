import Foundation

struct Notice: Equatable {
    enum Kind: String, CaseIterable { case paused, ending, limit, heat }

    let kind: Kind
    let title: String
    let body: String
}

struct Notices {
    private var last: DaemonStatus?
    private var warned: (until: Date, before: Int)?
    private var warm = false
    private var limited = false

    mutating func next(_ s: DaemonStatus, _ options: Options, now: Date = Date()) -> [Notice] {
        guard s.running else { return [] }
        defer { last = s }
        let alerts = options.alerts
        let left = s.choice.until.map { max(1, Int(($0.timeIntervalSince(now) / 60).rounded(.up))) }
        let told = limited
        if let closing = s.closedMinutesLeft, closing <= alerts.ending {
            let counting = s.holding && s.lidClosed == true && s.power == "battery"
            let ends = s.choice.until != nil && warned?.until == s.choice.until
            limited = limited || (counting && closing < left ?? .max && !ends)
        } else {
            limited = false
        }
        let soon =
            !limited && s.pause == nil && s.next(options.ending) != nil && left.map { $0 <= alerts.ending } ?? false
        defer { if soon, let until = s.choice.until { warned = (until, alerts.ending) } }
        let warmer = isWarmer(s, alerts.heat)
        guard let last else { return [] }
        var list: [Notice] = []
        if alerts.paused, let pause = s.pause, last.pause == nil {
            list.append(
                Notice(
                    kind: .paused, title: pause.title,
                    body: [pause.cause, pause.resume].compactMap { $0.map { $0 + "." } }.joined(separator: " ")))
        }
        if warmer, let celsius = s.celsius {
            list.append(
                Notice(
                    kind: .heat, title: tr("Battery at \(celsius)°C with the lid closed", "닫은 Mac의 배터리 \(celsius)°C"),
                    body: tr("It pauses at \(s.heatLimit)°C.", "\(s.heatLimit)°C가 되면 중지합니다.")))
        }
        let known = warned.map { $0.until == s.choice.until && $0.before <= alerts.ending } ?? false
        if let left, soon, !known, last.choice.until == s.choice.until, let next = s.next(options.ending) {
            let title =
                switch next {
                case .nothing: tr("Turns off in \(left) min", "\(left)분 뒤 꺼집니다")
                case .screen: tr("The screen turns off in \(left) min", "\(left)분 뒤 화면이 꺼집니다")
                case .sleep: tr("Your Mac sleeps in \(left) min", "\(left)분 뒤 절전됩니다")
                }
            list.append(
                Notice(
                    kind: .ending, title: title,
                    body: tr("To keep it on, choose a time again.", "더 쓰려면 켜 둘 시간을 다시 고르세요.")))
        }
        if limited, !told, let closing = s.closedMinutesLeft {
            list.append(
                Notice(
                    kind: .limit, title: tr("Pauses in \(closing) min", "\(closing)분 뒤 중지됩니다"),
                    body: tr(
                        "That makes \(s.choice.closedHours) hr closed on battery. Connect power to keep it on.",
                        "덮개를 닫고 배터리로 쓴 지 \(s.choice.closedHours)시간이 됩니다. 전원을 연결하면 계속 켜집니다.")))
        }
        return list
    }

    private mutating func isWarmer(_ s: DaemonStatus, _ before: Int) -> Bool {
        guard before > 0, s.lidClosed != false else {
            warm = false
            return false
        }
        guard s.lidClosed == true, let celsius = s.celsius else { return false }
        let known = warm
        warm = celsius >= s.heatLimit - before - (known ? Choice.cooled : 0) && (known || s.holding)
        return warm && !known
    }
}

struct TimeUp {
    private var until: Date?
    private var offAt: Int?

    mutating func happened(_ s: DaemonStatus, now: Date = Date()) -> Bool {
        guard s.running else { return false }
        if s.choice.until != nil {
            (until, offAt) = (s.holding ? s.choice.until : nil, s.offAt)
            return false
        }
        guard let until, now.timeIntervalSince(until) < 60, !s.wanted, s.offAt == offAt else {
            self.until = nil
            return false
        }
        guard now >= until, s.sleepDisabled == false else {
            if now < until.addingTimeInterval(-10) { self.until = nil }
            return false
        }
        self.until = nil
        return s.lidClosed != nil && !s.sleepsAtOnce
    }
}
