import Foundation

enum MenuCommand: Equatable {
    /// Install, update or repair the service.
    case service
    /// On for this many minutes, whatever the triggers say; 0 has no end.
    case manual(Int)
    /// Off now, also if a trigger is met. The next one turns it on again.
    case off
    case choose(Choice)
    case set(Options)
    case login, update, restart, lockSettings, noticeSettings, quit
    case settings(SettingsPane?)
}

/// Everything the panel and the settings window show.
struct MenuSnapshot: Equatable {
    var status = DaemonStatus()
    /// Counts down while a timer runs.
    var minutesLeft: Int?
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
    var updateTitle = tr("업데이트 확인", "Check for Updates")
    var updateNote: String?
    var adminReady = true
    var serviceAvailable = true
    var busy = false
    var installing = false
    /// Other apps and tools that keep the Mac awake, as paths; nil if unreadable.
    var others: [String]? = []
    var recent: LogEvent.ReadResult?

    static func timeTitle(_ minutes: Int) -> String {
        if minutes == 0 { return tr("무제한", "No limit") }
        return minutes % 60 == 0 ? tr("\(minutes / 60)시간", "\(minutes / 60)h") : tr("\(minutes)분", "\(minutes)m")
    }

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
        guard status.holding, status.issue == nil, let minutesLeft else { return status.summary }
        let (left, next) = (DaemonStatus.duration(minutesLeft), status.next)
        return tr("\(left) 남음 · 끝나면 \(next)", "\(left) left · then \(next)")
    }

    /// “0:42” next to the menu bar icon.
    var timeLeft: String? {
        guard options.countdown, status.holding, let minutesLeft else { return nil }
        return "\(minutesLeft / 60):" + (minutesLeft % 60 < 10 ? "0" : "") + "\(minutesLeft % 60)"
    }

    /// The time on the button. One set elsewhere gets the closest.
    var time: Int {
        guard let minutesLeft else { return status.choice.unlimited ? 0 : lastTime }
        if lastTime > 0, minutesLeft <= lastTime { return lastTime }
        return Options.times.first { minutesLeft <= $0 } ?? 0
    }

    /// Which of the two buttons is lit. Neither while a trigger keeps it on.
    var manual: Bool { status.running && status.choice.manual }
    var off: Bool { !manual && !status.holding }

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
