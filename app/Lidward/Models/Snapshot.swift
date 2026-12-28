import Foundation

enum MenuCommand: Equatable {
    /// Install, update or repair the service.
    case service
    case on(Span)
    /// Off now, also on power. The next connection turns it on again.
    case off
    case choose(Choice)
    case set(Options)
    case login(Bool)
    case update, quit
    /// Saves the log where the user wants it.
    case export
    case open(SystemPane)
    case settings(SettingsPane?)
}

/// For how long it stays on.
enum Span: Hashable {
    /// While external power is connected.
    case power
    /// 0 has no end.
    case minutes(Int)

    var title: String {
        switch self {
        case .power: tr("전원 연결 동안", "If Plugged In")
        case .minutes(0): tr("무제한", "No Limit")
        case .minutes(let m): m % 60 == 0 ? tr("\(m / 60)시간", "\(m / 60)h") : tr("\(m)분", "\(m)m")
        }
    }

    /// For VoiceOver, which reads “30m” as meters.
    var spoken: String {
        guard case .minutes(let m) = self, m > 0, !Language.korean else { return title }
        let (count, unit) = m % 60 == 0 ? (m / 60, "hour") : (m, "minute")
        return "\(count) \(unit)" + (count == 1 ? "" : "s")
    }
}

/// Everything the panel and the settings window show.
struct MenuSnapshot: Equatable {
    var status = DaemonStatus()
    /// Counts down while a timer runs.
    var secondsLeft: Int?
    var panel: BrightnessSession.State = .normal
    var brightnessAvailable = true
    /// The time the user picked last.
    var lastTime = 0
    var options = Options()
    /// When macOS asks for the password once the screen is off; nil until read.
    var screenLock: ScreenLock.Answer?
    var login = false
    var noticesAllowed = true
    var updateReady = true
    var updateBusy = false
    var updateFound = false
    var updateTitle = Words.checkForUpdates
    var updateNote: String?
    var adminReady = true
    var serviceAvailable = true
    var busy = false
    var installing = false
    /// Other apps and tools that keep the Mac awake, as paths; nil if unreadable.
    var others: [String]? = []
    var recent: LogEvent.ReadResult?

    var glyph: MenuBarIcon.Glyph {
        if serviceStep != nil || status.issue != nil { return status.holding ? .alertOn : .alert }
        if status.pause != nil { return .pause }
        if status.holding { return byPower ? .onPower : .on }
        return status.externalHold ? .alert : .off
    }

    /// The service takes up to a second to notice the end. Until then it is 0.
    private var left: Int? { secondsLeft ?? status.choice.until.map { _ in 0 } }

    private var remaining: Int? { status.holding ? status.graceSeconds ?? left : nil }

    /// Counts down in the menu bar and in the panel.
    var countdown: String? { remaining.map(DaemonStatus.countdown) }

    /// The same for VoiceOver, which reads “1:59:48” like a time of day.
    var spokenCountdown: String {
        let locale = Locale(identifier: Language.korean ? "ko" : "en")
        return remaining.map { Duration.seconds($0).formatted(.units(width: .wide).locale(locale)) } ?? ""
    }

    /// The panel's large line: the time left or the state, never a reading.
    var headline: String {
        if serviceStep != nil || status.issue != nil { return status.title }
        if status.pause != nil { return tr("중지됨", "Paused") }
        return countdown ?? (status.holding ? tr("켜짐", "On") : tr("꺼짐", "Off"))
    }

    /// The line below it: what changes the state, or what to do.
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

    /// The state in words for VoiceOver. During the wait after a power cut they
    /// say how long it still takes.
    var spoken: String {
        status.title + ", " + (serviceStep == nil && status.graceSeconds != nil ? status.summary : note)
    }

    /// The temperature that the reason for a pause quotes. It stands out there
    /// and leaves the last line.
    var quoted: Reading? {
        status.phase == "thermal" ? status.vitals.first { $0.alert && note.contains($0.short) } : nil
    }

    /// What the menu bar shows next to the mark.
    var menuTime: String? {
        options.countdown && [.on, .onPower].contains(glyph) ? countdown : nil
    }

    /// What the switch shows. It stays on during a pause.
    var isOn: Bool { status.wanted }

    /// The chosen time, which is also what the switch turns on. One set
    /// elsewhere gets the closest.
    var span: Span {
        if status.choice.unlimited { return .minutes(0) }
        if let left {
            // The service may round the end up.
            return .minutes(([lastTime] + times).first { $0 > 0 && left <= $0 * 60 + 5 } ?? times[times.count - 1])
        }
        return isOn || plugged ? .power : .minutes(lastTime)
    }

    /// On, and only for as long as power is connected.
    private var byPower: Bool { status.choice.onPower && !status.choice.unlimited && left == nil }
    /// Power can keep it on right now, if the user wants that at all.
    private var plugged: Bool { status.choice.onPower && status.power == "AC" }

    /// The times to choose from. One picked in an earlier version keeps its
    /// place until another is picked.
    var times: [Int] {
        var times = Options.times
        if lastTime > 0, !times.contains(lastTime) {
            times[times.firstIndex { $0 > lastTime } ?? times.count - 1] = lastTime
        }
        return times
    }
    /// Also chosen while the wait after a power cut runs.
    var canFollowPower: Bool { status.power == "AC" || span == .power }

    var canChoose: Bool { status.canChoose && !busy }
    var canDim: Bool { brightnessAvailable && !busy }

    /// Trouble with the built-in screen. Keeping awake still works.
    var screenNote: String? {
        if !brightnessAvailable { return tr("이 화면은 밝기 조절을 지원하지 않음", "This screen’s brightness can’t be changed") }
        return panel == .retrying ? tr("화면 밝기를 다시 조절하는 중", "Trying to change the brightness again") : nil
    }

    /// What must happen with the service before anything can be chosen.
    struct ServiceStep: Equatable {
        let title: String
        let note: String
        let enabled: Bool
    }

    var serviceStep: ServiceStep? {
        guard let action = status.serviceAction else { return nil }
        if installing { return ServiceStep(title: action, note: tr("설치 중", "Installing"), enabled: false) }
        let blocked = serviceAvailable ? nil : tr("Lidward를 종료하고 다시 여세요", "Quit Lidward and open it again")
        let wait = status.running ? status.serviceWaitReason : nil
        return ServiceStep(
            title: action, note: blocked ?? wait ?? status.summary,
            enabled: !busy && blocked == nil && wait == nil && adminReady && !updateBusy)
    }
}
