import Foundation

enum MenuCommand: Equatable {
    case service, checkServiceVersion
    case power(Bool)
    case task(Bool)
    /// Minutes from now, or `nil` to end the timer.
    case timer(Int?)
    case floor(Int)
    case idle(Int)
    case login, automatic, update, logs, restart, quit
}

/// One of the three conditions in the panel.
struct Tile: Equatable {
    enum Kind { case power, task, timer }
    /// `live` keeps the Mac awake now, `waiting` is on but not true yet.
    enum Mode { case live, waiting, off }

    let kind: Kind
    let mode: Mode
    let note: String

    var title: String {
        switch kind {
        case .power: tr("전원", "Power")
        case .task: tr("작업", "Task")
        case .timer: tr("시간", "Timer")
        }
    }

    var symbol: String {
        switch kind {
        case .power: "powerplug.fill"
        case .task: "terminal.fill"
        case .timer: "timer"
        }
    }

    var help: String {
        switch kind {
        case .power: tr("전원이 연결된 동안 켜 둡니다.", "Stays on while power is connected.")
        case .task:
            tr(
                "Codex나 caffeinate처럼 터미널 도구가 잠자기를 막는 동안 켜 둡니다. 배터리에서도 유지합니다.",
                "Stays on while a command-line tool such as Codex or caffeinate blocks sleep, even on battery.")
        case .timer: tr("정한 시간 동안 켜 둡니다. 배터리에서도 유지합니다.", "Stays on for a set time, even on battery.")
        }
    }

    /// The timer opens a list instead.
    var command: MenuCommand? {
        switch kind {
        case .power: .power(mode == .off)
        case .task: .task(mode == .off)
        case .timer: nil
        }
    }
}

struct MenuSnapshot: Equatable {
    var status = DaemonStatus()
    var panel: BrightnessSession.State = .normal
    var brightnessAvailable = true
    var measuredBrightness: Float?
    var idleMinutes = 5
    /// Whole minutes left on the timer, rounded up.
    var timerMinutes: Int?
    var login = false
    var automatic = true
    var updateReady = true
    var updateBusy = false
    var updateTitle = tr("업데이트 확인", "Check for Updates")
    var updateNote: String?
    var adminReady = true
    var serviceAvailable = true
    var busy = false
    var recent: LogEvent.ReadResult?

    static let delays = [0, 1, 5, 10, 15]
    static let floors = [10, 20, 30, 40, 50]
    static let timers = [30, 60, 120, 240, 480]

    static func delayTitle(_ minutes: Int) -> String {
        minutes == 0 ? tr("사용 안 함", "Off") : duration(minutes)
    }

    static func duration(_ minutes: Int) -> String {
        let (h, m) = (minutes / 60, minutes % 60)
        if h == 0 { return tr("\(m)분", "\(m) min") }
        return m == 0 ? tr("\(h)시간", "\(h) hr") : tr("\(h)시간 \(m)분", "\(h) hr \(m) min")
    }

    enum Light: CaseIterable { case on, off, stopped }

    var light: Light {
        if status.holding { return .on }
        return status.running && status.protecting ? .stopped : .off
    }

    var glyph: MenuBarIcon.Glyph { notice == nil ? MenuBarIcon.glyph(for: status) : .alert }

    /// Trouble with the panel brightness. The hold itself still works.
    var notice: String? {
        guard status.running, status.issue == nil else { return nil }
        if panel == .retrying { return tr("화면 밝기 조절 재시도 중", "Retrying screen brightness") }
        if panel == .checking { return tr("화면 밝기 확인 중", "Checking screen brightness") }
        if status.holding && !brightnessAvailable { return tr("화면 밝기 조절 불가", "Can’t dim this screen") }
        return nil
    }

    var footer: String {
        notice ?? tr("배터리 \(status.floor)%에서 멈춤", "Stops at \(status.floor)% battery")
    }

    var tiles: [Tile] {
        let holding = status.holding
        func tile(_ kind: Tile.Kind, _ key: String, _ now: Bool, _ live: String) -> Tile {
            guard status.conditions.contains(key) else { return Tile(kind: kind, mode: .off, note: tr("꺼짐", "Off")) }
            let mode: Tile.Mode = holding && now ? .live : .waiting
            return Tile(kind: kind, mode: mode, note: mode == .live ? live : tr("기다리는 중", "Waiting"))
        }
        let left = timerMinutes.map(Self.duration) ?? tr("곧 끝남", "Ending")
        var timer = tile(.timer, "timer", true, left)
        // Protection pauses the hold, not the clock.
        if timer.mode == .waiting { timer = Tile(kind: .timer, mode: .waiting, note: left) }
        return [
            tile(.power, "ac", status.power == "AC", tr("적용 중", "Active")),
            tile(.task, "task", status.task != nil, status.task ?? ""),
            timer,
        ]
    }

    struct Remote: Equatable {
        let ready: Bool
        let title: String
        let note: String
    }

    /// Whether a closed Mac stays reachable. The remote app itself is not checked.
    var remote: Remote {
        let sleeps = tr("잠들 수 있음", "Can sleep")
        let risk = tr("원격이 끊길 수 있음", "Remote may disconnect")
        if status.holding {
            return status.displayHeld
                ? Remote(
                    ready: true, title: tr("원격 접속 준비됨", "Remote access ready"), note: tr("화면 잠기지 않음", "Won’t lock"))
                : Remote(ready: false, title: risk, note: tr("화면 잠길 수 있음", "May lock"))
        }
        guard status.running, status.issue == nil else {
            return Remote(ready: false, title: tr("원격 상태 확인 불가", "Remote status unknown"), note: "")
        }
        if status.protecting { return Remote(ready: false, title: risk, note: sleeps) }
        return Remote(ready: false, title: tr("덮으면 원격이 끊김", "Disconnects if closed"), note: sleeps)
    }

    var screenSummary: String {
        let lid: String =
            switch status.running ? status.lidClosed : nil {
            case true: tr("덮개 닫힘", "Lid closed")
            case false: tr("덮개 열림", "Lid open")
            case nil: tr("덮개 미확인", "Lid unknown")
            }
        guard let level = measuredBrightness, (0...1).contains(level) else {
            return lid + tr(" · 내장 화면 밝기 미확인", " · Built-in screen brightness unknown")
        }
        let percent = Int((level * 100).rounded())
        return lid + tr(" · 내장 화면 밝기 \(percent)%", " · Built-in screen at \(percent)%")
    }

    /// What must happen with the service before conditions can be chosen.
    struct ServiceStep: Equatable {
        let title: String
        let note: String
        let command: MenuCommand
        let enabled: Bool
    }

    var serviceStep: ServiceStep? {
        let versions = status.versionLabel(appVersion: appVersion)
        if status.serviceVersionUnknown {
            return ServiceStep(
                title: tr("서비스 버전 다시 확인", "Check Service Version Again"), note: versions,
                command: .checkServiceVersion, enabled: !busy && !updateBusy)
        }
        guard let action = status.serviceAction else { return nil }
        let wait = status.running ? status.serviceWaitReason : nil
        let blocked = serviceAvailable ? nil : tr("이 앱에 서비스가 들어 있지 않습니다.", "This copy of the app has no service.")
        return ServiceStep(
            title: action,
            note: blocked ?? wait ?? tr("관리자 암호가 한 번 필요합니다.", "Asks once for an administrator password."),
            command: .service, enabled: !busy && serviceAvailable && adminReady && !updateBusy)
    }
}
