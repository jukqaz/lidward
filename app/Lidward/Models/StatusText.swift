import Foundation

enum SafetyStop {
    case heat, battery, unreadBattery, time

    var title: String {
        switch self {
        case .heat: tr("Paused: Heat", "발열로 중지됨")
        case .battery: tr("Paused: Low Battery", "배터리 부족으로 중지됨")
        case .unreadBattery: tr("Paused: Battery Unreadable", "배터리를 못 읽어 중지됨")
        case .time: tr("Paused: Time Limit", "시간 제한으로 중지됨")
        }
    }
}

extension String {
    var oneLine: String { replacing("\n", with: " ") }
}

extension DaemonStatus {
    var serviceWaitReason: String? {
        var report = self
        if lidClosed == false, needsServiceUpdate { report.settingsError = nil }
        if let reason = report.updateWaitReason { return reason }
        if lidClosed == true {
            guard let thermalPressure, let battery else { return Words.checking }
            if !(0...2).contains(thermalPressure) { return tr("macOS reports overheating", "macOS 과열 경고 중") }
            if battery < 20 { return tr("Needs 20% battery", "배터리 20% 이상 필요") }
        }
        return nil
    }

    var updateWaitReason: String? {
        guard installed else { return tr("Finish setup first", "먼저 설치하세요") }
        if switchedOff { return serviceNote.oneLine }
        guard running, power == "AC" || power == "battery", let lidClosed else {
            return Words.checking
        }
        if power == "battery" { return tr("Connect power", "전원을 연결하세요") }
        if discharging { return Self.weakPower }
        if settingsError != nil { return tr("Choose a setting again", "설정을 다시 고르세요") }
        if externalHold && (lidClosed || !wantsHold) {
            return tr("Turn off the other app", "다른 앱의 절전 방지를 끄세요")
        }
        if lidClosed, issue == nil, phase == "released" { return tr("Open the lid", "덮개를 여세요") }
        guard pendingSleepDisabled == nil, issue == nil,
            lidClosed ? (phase == "holding" && displaySettled) : ["holding", "released"].contains(phase)
        else { return Words.checking }
        return nil
    }

    static var on: String { tr("Keep Awake On", "절전 방지 켜짐") }
    private static var unknown: String { tr("Status Unknown", "상태를 알 수 없음") }
    private static var turningOn: String { tr("Turning On", "켜는 중") }
    private static var turningOff: String { tr("Turning Off", "끄는 중") }
    private static var notOn: String { tr("Couldn’t Turn On", "켜지 못함") }
    private static var notOff: String { tr("Couldn’t Turn Off", "끄지 못함") }
    static var screenMayTurnOff: String { tr("Screen May Turn Off", "화면이 꺼질 수 있음") }
    static var settingsUnreadable: String { tr("Settings Unreadable", "설정을 읽지 못함") }
    private static var weakPower: String { tr("Plugged in, battery still draining", "전원을 연결했지만 배터리가 줄고 있음") }

    var issue: String? {
        if starting { return tr("Starting", "시작하는 중") }
        guard running else { return nil }
        if power != "AC" && power != "battery" { return Self.unknown }
        guard let sleepDisabled else { return Self.unknown }
        if wantsHold && !sleepDisabled { return refused ? Self.notOn : Self.turningOn }
        if !wantsHold && sleepDisabled && !externalHold { return refused ? Self.notOff : Self.turningOff }
        if !displayHeld && (displayRequested ?? holding) {
            return Self.screenMayTurnOff
        }
        if displayHeld && displayRequested == false { return Self.turningOff }
        if settingsError != nil { return Self.settingsUnreadable }
        return nil
    }

    var pause: (title: String, cause: String?, resume: String)? {
        guard running, protecting, wanted else { return nil }
        switch phase {
        case "thermal":
            let title = SafetyStop.heat.title
            let cool = heatLimit - Choice.cooled
            if let celsius, celsius >= cool {
                return (
                    title, tr("Battery at \(celsius)°C", "배터리 \(celsius)°C"),
                    tr("Resumes below \(cool)°C", "\(cool)°C 미만이면 다시 켜짐")
                )
            }
            if overheated {
                return (
                    title, tr("macOS heat warning", "macOS 과열 경고"),
                    tr("Resumes when the warning ends", "경고가 끝나면 다시 켜짐")
                )
            }
            if power == "battery", thermalPressure == 2 {
                return (
                    title, tr("macOS heat level 2", "macOS 발열 2단계"),
                    tr("Resumes at level 1", "1단계 이하면 다시 켜짐")
                )
            }
            return (title, nil, tr("Resumes when it cools down", "온도가 내려가면 다시 켜짐"))
        case "battery-low":
            let resume =
                power == "AC"
                ? tr("Resumes when charging starts", "충전이 시작되면 다시 켜짐")
                : tr("Resumes when plugged in", "전원을 연결하면 다시 켜짐")
            guard battery != nil else {
                return (SafetyStop.unreadBattery.title, nil, resume)
            }
            return (
                SafetyStop.battery.title, tr("Battery below \(choice.floor)%", "배터리 \(choice.floor)% 미만"), resume
            )
        default:
            let hours = choice.closedHours
            return (
                SafetyStop.time.title,
                tr("\(hours) hr closed on battery", "닫고 배터리로 \(hours)시간"),
                tr("Resumes when the lid opens", "덮개를 열면 다시 켜짐")
            )
        }
    }

    var title: String {
        if !installed { return tr("Setup Needed", "설치 필요") }
        if switchedOff { return tr("Service Off", "서비스 꺼짐") }
        if !fresh, !starting { return tr("Reinstall Needed", "다시 설치 필요") }
        if needsServiceUpdate { return tr("Update Needed", "업데이트 필요") }
        if let title = issue ?? pause?.title { return title }
        if wantsHold { return Self.on }
        return protecting || phase == "released"
            ? tr("Keep Awake Off", "절전 방지 꺼짐") : Words.checking
    }

    var serviceNote: String {
        switchedOff
            ? tr("Turn on both lidward\nitems in Login Items", "로그인 항목에서\nlidward를 모두 켜세요")
            : tr("Needs an admin password once", "관리자 암호 한 번 입력")
    }

    var issueNote: String {
        if settingsError != nil { return tr("Choose again below", "아래에서 다시 고르세요") }
        return issue == Self.notOn || issue == Self.notOff
            ? tr("macOS refused, trying again", "macOS가 거부해 다시 시도하는 중") : tr("Just a moment", "잠시 기다려 주세요")
    }

    var charge: String? {
        guard power == "battery", let battery else { return nil }
        let left = charging == true ? nil : minutes.map(Self.duration)
        return [tr("Battery \(battery)%", "배터리 \(battery)%"), left].compactMap { $0 }.joined(separator: ", ")
    }

    func next(_ ending: Ending) -> Ending? {
        if choice.onPower, power != "battery" { return nil }
        if externalHold { return .nothing }
        return sleepsAtOnce ? .sleep : ending
    }

    var clock: String? {
        choice.until.map(Self.time)
    }

    static func time(_ date: Date) -> String {
        var parts = Locale.Components(locale: .current)
        parts.languageComponents = .init(languageCode: Language.korean ? .korean : .english)
        parts.hourCycle = Locale.current.hourCycle
        return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(components: parts)))
    }

    static func countdown(_ seconds: Int) -> String {
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, two(seconds % 60))
        return hours > 0 ? "\(hours):\(two(minutes)):\(rest)" : "\(minutes):\(rest)"
    }

    static func duration(_ minutes: Int) -> String {
        let (hours, rest) = (minutes / 60, minutes % 60)
        let parts = [
            hours > 0 ? tr("\(hours)h", "\(hours)시간") : nil, rest > 0 || hours == 0 ? tr("\(rest)m", "\(rest)분") : nil,
        ]
        return parts.compactMap { $0 }.joined(separator: " ")
    }

    var serviceAction: String? {
        if !installed { return tr("Install", "설치") }
        if switchedOff { return tr("System Settings", "시스템 설정") }
        if !fresh { return starting ? nil : tr("Reinstall", "다시 설치") }
        return needsServiceUpdate ? tr("Update", "업데이트") : nil
    }
}
