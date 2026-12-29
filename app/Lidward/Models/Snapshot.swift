import Foundation

enum MenuCommand: Equatable {
    case service
    case on(Span)
    case off
    case choose(Choice)
    case set(Options)
    case login(Bool)
    case update, quit
    case export
    case open(SystemPane)
    case settings(SettingsPane?)
}

enum Span: Hashable {
    case power
    case minutes(Int)

    var title: String {
        switch self {
        case .power: tr("전원 연결 동안", "If Plugged In")
        case .minutes(0): tr("무제한", "No Limit")
        case .minutes(let m): m % 60 == 0 ? tr("\(m / 60)시간", "\(m / 60)h") : tr("\(m)분", "\(m)m")
        }
    }

    var spoken: String {
        guard case .minutes(let m) = self, m > 0, !Language.korean else { return title }
        let (count, unit) = m % 60 == 0 ? (m / 60, "hour") : (m, "minute")
        return "\(count) \(unit)" + (count == 1 ? "" : "s")
    }
}

struct MenuSnapshot: Equatable {
    var status = DaemonStatus()
    var secondsLeft: Int?
    var panel: BrightnessSession.State = .normal
    var brightnessAvailable = true
    var lastTime = 0
    var options = Options()
    var screenLock: ScreenLock.Answer?
    var login = false
    var noticesAllowed = true
    var updateReady = true
    var updateBusy = false
    var updatePercent: Int?
    var updateFound = false
    var updateTitle = Words.checkForUpdates
    var updateNote: String?
    var adminReady = true
    var serviceAvailable = true
    var busy = false
    var installing = false
    var exporting = false
    var others: [String]? = []
    var recent: LogEvent.ReadResult?

    var glyph: MenuBarIcon.Glyph {
        if serviceStep != nil || status.issue != nil { return status.holding ? .alertOn : .alert }
        if status.pause != nil { return .pause }
        if status.holding { return byPower ? .onPower : .on }
        return status.externalHold ? .alert : .off
    }

    private var left: Int? { secondsLeft ?? status.choice.until.map { _ in 0 } }

    private var remaining: Int? { status.holding ? status.graceSeconds ?? left : nil }

    var countdown: String? { remaining.map(DaemonStatus.countdown) }

    var spokenCountdown: String {
        let locale = Locale(identifier: Language.korean ? "ko" : "en")
        return remaining.map { Duration.seconds($0).formatted(.units(width: .wide).locale(locale)) } ?? ""
    }

    var headline: String {
        if installing, serviceStep != nil { return Words.installing }
        if serviceStep != nil || status.issue != nil { return status.title }
        if status.pause != nil { return tr("중지됨", "Paused") }
        return countdown ?? (status.holding ? tr("켜짐", "On") : tr("꺼짐", "Off"))
    }

    var note: String {
        if let serviceStep { return serviceStep.note }
        guard countdown != nil, status.issue == nil else { return status.summary }
        guard status.graceSeconds == nil, let end = status.clock else {
            return tr("전원 끊김 · 끝나면 꺼짐", "Unplugged · then off")
        }
        return switch status.next(options.ending) {
        case nil: tr("\(end) 이후에도 켜짐", "Stays on after \(end)")
        case .nothing: tr("\(end)에 꺼짐", "Off at \(end)")
        case .screen: tr("\(end)에 화면 꺼짐", "Screen off at \(end)")
        case .sleep: tr("\(end)에 절전", "Sleeps at \(end)")
        }
    }

    var spoken: String {
        let title = installing ? headline : status.title
        return title + ", " + (serviceStep == nil && status.graceSeconds != nil ? status.summary : note)
    }

    var quoted: Reading? {
        status.phase == "thermal" ? status.vitals.first { $0.alert && note.contains($0.short) } : nil
    }

    var menuTime: String? {
        options.countdown && [.on, .onPower].contains(glyph) ? countdown : nil
    }

    var isOn: Bool { status.wanted }

    var span: Span {
        if status.choice.unlimited { return .minutes(0) }
        if let left {
            return .minutes(([lastTime] + times).first { $0 > 0 && left <= $0 * 60 + 5 } ?? times[times.count - 1])
        }
        return isOn || plugged ? .power : .minutes(lastTime)
    }

    private var byPower: Bool { status.choice.onPower && !status.choice.unlimited && left == nil }
    private var plugged: Bool { status.choice.onPower && status.power == "AC" }

    var times: [Int] {
        var times = Options.times
        if lastTime > 0, !times.contains(lastTime) {
            times[times.firstIndex { $0 > lastTime } ?? times.count - 1] = lastTime
        }
        return times
    }
    var canFollowPower: Bool { status.power == "AC" || span == .power }

    var canChoose: Bool { status.canChoose && !busy }
    var canDim: Bool { brightnessAvailable && !busy }

    var screenNote: String? {
        if !brightnessAvailable { return tr("이 화면은 밝기 조절을 지원하지 않음", "This screen’s brightness can’t be changed") }
        return panel == .retrying ? tr("화면 밝기를 다시 조절하는 중", "Trying to change the brightness again") : nil
    }

    struct ServiceStep: Equatable {
        let title: String
        let note: String
        let enabled: Bool
    }

    var serviceStep: ServiceStep? {
        guard let action = status.serviceAction else { return nil }
        if installing {
            let note = tr("암호를 입력하면 몇 초 안에 끝남", "Takes a few seconds after you enter the password")
            return ServiceStep(title: action, note: note, enabled: false)
        }
        if status.switchedOff { return ServiceStep(title: action, note: status.summary, enabled: !busy) }
        let blocked = serviceAvailable ? nil : tr("Lidward를 종료하고 다시 여세요", "Quit Lidward and open it again")
        let wait = status.running ? status.serviceWaitReason : nil
        return ServiceStep(
            title: action, note: blocked ?? wait ?? status.summary,
            enabled: !busy && blocked == nil && wait == nil && adminReady && !updateBusy)
    }
}
