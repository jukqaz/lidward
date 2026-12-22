import Foundation

enum MenuCommand: Equatable {
    case service, checkServiceVersion
    /// While plugged in: stay on, or sleep.
    case power(Bool)
    case battery(BatteryChoice)
    case floor(Int)
    case idle(Int)
    case login, automatic, update, logs, restart, quit
}

/// What a closed Mac does on battery.
enum BatteryChoice: Equatable {
    case sleep, task
    case minutes(Int)
}

/// What a closed Mac does on one supply: a row in the panel.
struct Supply: Equatable {
    enum Kind { case power, battery }

    let kind: Kind
    /// The Mac runs on this supply now.
    let now: Bool
    let value: String

    var title: String { kind == .power ? tr("충전 중", "Charger") : tr("배터리", "Battery") }
    var symbol: String { kind == .power ? "powerplug.fill" : "battery.75percent" }
    var help: String {
        kind == .power
            ? tr("충전기를 연결한 동안 덮개를 닫으면 어떻게 할지 고릅니다.", "What a closed Mac does while plugged in.")
            : tr(
                "배터리로 쓰는 동안 덮개를 닫으면 어떻게 할지 고릅니다. 끝나면 다시 잠자기로 돌아갑니다.",
                "What a closed Mac does on battery. It goes back to sleeping afterwards.")
    }
}

struct MenuSnapshot: Equatable {
    var status = DaemonStatus()
    var panel: BrightnessSession.State = .normal
    var brightnessAvailable = true
    var measuredBrightness: Float?
    var idleMinutes = 5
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
    /// A closed Mac on battery stops after 4 hours anyway.
    static let timers = [30, 60, 120, 240]

    static func delayTitle(_ minutes: Int) -> String {
        minutes == 0 ? tr("사용 안 함", "Off") : duration(minutes)
    }

    static func duration(_ minutes: Int) -> String {
        minutes < 60 ? tr("\(minutes)분", "\(minutes) min") : tr("\(minutes / 60)시간", "\(minutes / 60) hr")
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

    var supplies: [Supply] {
        // Without the charger rule, the battery choice also counts while plugged in.
        let plugged = status.conditions.contains("ac") ? tr("켜 두기", "Stay on") : status.batteryChoice
        return [
            Supply(kind: .power, now: status.running && status.power == "AC", value: plugged),
            Supply(kind: .battery, now: status.running && status.power == "battery", value: status.batteryChoice),
        ]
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
