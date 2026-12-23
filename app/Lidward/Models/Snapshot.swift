import Foundation

enum MenuCommand: Equatable {
    /// Install, update or repair the service.
    case service
    case on(Span)
    /// Off now, also on power. The next connection turns it on again.
    case off
    case choose(Choice)
    case set(Options)
    case login, update, restart, quit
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
        case .power: tr("전원 연결 동안", "While Plugged In")
        case .minutes(0): tr("무제한", "No Limit")
        case .minutes(let m): m % 60 == 0 ? tr("\(m / 60)시간", "\(m / 60)h") : tr("\(m)분", "\(m)m")
        }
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
    /// macOS logs out after so many minutes without input; 0 is never.
    var logoutMinutes = 0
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

    enum Sky: CaseIterable { case day, night, cloudy }

    /// Sun while on, moon while off, clouds while a safety limit or another
    /// app overrides the choice.
    var sky: Sky {
        if status.holding { return .day }
        return status.pause != nil || status.externalHold ? .cloudy : .night
    }

    var glyph: MenuBarIcon.Glyph {
        if serviceStep != nil || status.issue != nil || status.pause != nil { return .alert }
        if status.holding { return .on }
        return status.externalHold ? .alert : .off
    }

    /// The line under the title: what changes the state, or what to do.
    var note: String {
        if let serviceStep { return serviceStep.note }
        guard status.holding, status.issue == nil, let secondsLeft else { return status.summary }
        let left = DaemonStatus.countdown(secondsLeft)
        let next =
            switch status.next(options.ending) {
            case nil: tr("끝나도 켜짐", "then still on")
            case .nothing: tr("끝나면 꺼짐", "then off")
            case .screen: tr("끝나면 화면 꺼짐", "then screen off")
            case .sleep: tr("끝나면 절전", "then sleep")
            }
        return tr("\(left) 남음", "\(left) left") + " · " + next
    }

    /// What the menu bar shows next to the icon: for how long it stays on.
    enum Stay: Equatable {
        case time(String)
        case unlimited, power
    }

    var stay: Stay? {
        guard options.countdown, status.holding else { return nil }
        if let seconds = status.graceSeconds ?? secondsLeft { return .time(DaemonStatus.countdown(seconds)) }
        if status.choice.unlimited { return .unlimited }
        return status.choice.onPower ? .power : nil
    }

    /// What the switch shows. It stays on during a pause.
    var isOn: Bool { status.wanted }

    /// The time in the menu, which is also what the switch turns on. One set
    /// elsewhere gets the closest.
    var span: Span {
        if status.choice.unlimited { return .minutes(0) }
        if let secondsLeft {
            // The service may round the end up.
            return .minutes(([lastTime] + Options.times).first { secondsLeft <= $0 * 60 + 5 } ?? 0)
        }
        return isOn || plugged ? .power : .minutes(lastTime)
    }

    /// Power can keep it on right now, if the user wants that at all.
    private var plugged: Bool { status.choice.onPower && status.power == "AC" }
    var spans: [Span] { (plugged ? [.power] : []) + Options.times.map(Span.minutes) }

    var canChoose: Bool { status.canChoose && !busy }
    var canDim: Bool { brightnessAvailable && !busy }

    /// Trouble with the built-in screen. Keeping awake still works.
    var screenNote: String? {
        if !brightnessAvailable { return tr("이 화면은 밝기 조절을 지원하지 않습니다.", "This screen’s brightness can’t be changed.") }
        return panel == .retrying ? tr("화면 밝기를 다시 조절하는 중입니다.", "Trying to change the brightness again.") : nil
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
        let blocked = serviceAvailable ? nil : tr("Lidward를 다시 받으세요", "Download Lidward again")
        let wait = status.running ? status.serviceWaitReason : nil
        return ServiceStep(
            title: action, note: blocked ?? wait ?? status.summary,
            enabled: !busy && blocked == nil && wait == nil && adminReady && !updateBusy)
    }
}
