import Foundation

enum MenuCommand: Equatable {
    /// Install, update or repair the service.
    case service
    case mode(KeepMode)
    /// Stay on for this many minutes; `nil` ends the timer early.
    case timer(Int?)
    case floor(Int)
    case closedHours(Int)
    case idle(Int)
    case idleFloor(Int)
    case lockOnOpen(Bool)
    case wifi, lockSettings
    case login, notify, countdown, automatic, update, restart, settings, status, quit
}

/// Everything the panel and the settings window show.
struct MenuSnapshot: Equatable {
    var status = DaemonStatus()
    /// Counts down while a timer runs.
    var minutesLeft: Int?
    var panel: BrightnessSession.State = .normal
    var brightnessAvailable = true
    /// The timer button the user pressed.
    var timerMinutes: Int?
    var idleMinutes = 0
    var idleFloor = 20
    /// When macOS asks for the password once the screen is off; nil until read.
    var screenLock: ScreenLock.Answer?
    var wifi = false
    var login = false
    var notify = true
    /// Show the time left next to the icon.
    var countdown = true
    var automatic = true
    var updateReady = true
    var updateBusy = false
    var updateTitle = tr("업데이트 확인", "Check for Updates")
    var updateNote: String?
    var adminReady = true
    var serviceAvailable = true
    var busy = false
    var installing = false
    /// Other apps and tools that keep the Mac awake, as paths; nil if unreadable.
    var others: [String]? = []
    var recent: LogEvent.ReadResult?

    static let delays = [0, 1, 5, 10, 15]
    static let floors = 10...50
    static let idleFloors = 0...50
    static let closedHours = [1, 2, 4, 8, 12]
    static let timers = [30, 60, 120, 240]

    static func delayTitle(_ minutes: Int) -> String {
        minutes == 0 ? tr("안 함", "Never") : tr("\(minutes)분 후", "After \(minutes) min")
    }

    static func timerTitle(_ minutes: Int) -> String {
        minutes < 60 ? tr("\(minutes)분", "\(minutes)m") : tr("\(minutes / 60)시간", "\(minutes / 60)h")
    }

    static func hoursTitle(_ hours: Int) -> String { tr("\(hours)시간 후", "After \(hours) hr") }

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
        let (left, next) = (DaemonStatus.duration(minutesLeft), status.mode.next)
        return tr("\(left) 남음 · 끝나면 \(next)", "\(left) left · then \(next)")
    }

    /// “0:42” next to the menu bar icon.
    var timeLeft: String? {
        guard countdown, status.holding, let minutesLeft else { return nil }
        return "\(minutesLeft / 60):" + (minutesLeft % 60 < 10 ? "0" : "") + "\(minutesLeft % 60)"
    }

    /// The timer button to highlight. One set elsewhere gets the closest.
    var pickedTimer: Int? {
        guard status.running, let minutesLeft else { return nil }
        if let timerMinutes, minutesLeft <= timerMinutes { return timerMinutes }
        return Self.timers.first { minutesLeft <= $0 } ?? Self.timers.last
    }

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
