import Foundation

/// A safety stop. It has the same name in the notice, the log and VoiceOver.
enum SafetyStop: CaseIterable {
    case heat, battery, time

    var title: String {
        switch self {
        case .heat: tr("발열로 중지됨", "Paused: Heat")
        case .battery: tr("배터리 부족으로 중지됨", "Paused: Low Battery")
        case .time: tr("시간 제한으로 중지됨", "Paused: Time Limit")
        }
    }

    /// How often it happened, in a list.
    func times(_ count: Int) -> String {
        switch self {
        case .heat: tr("발열 \(count)회", "Heat \(count)")
        case .battery: tr("배터리 부족 \(count)회", "Low battery \(count)")
        case .time: tr("시간 제한 \(count)회", "Time limit \(count)")
        }
    }
}

/// What the state is called, in short everyday words.
extension DaemonStatus {
    /// Why the service can't be replaced now. Closed Macs need extra care,
    /// because a failed handoff puts them to sleep.
    var serviceWaitReason: String? {
        var report = self
        // Nothing can be chosen again before the update.
        if lidClosed == false, needsServiceUpdate { report.settingsError = nil }
        if let reason = report.updateWaitReason { return reason }
        if lidClosed == true {
            guard let thermalPressure, let battery else { return Words.checking }
            if !(0...2).contains(thermalPressure) { return tr("macOS 과열 경고 중", "macOS reports overheating") }
            if battery < 20 { return tr("배터리 20% 이상 필요", "Needs 20% battery") }
        }
        return nil
    }

    var updateWaitReason: String? {
        guard installed else { return tr("먼저 설치하세요", "Finish setup first") }
        guard running, !serviceVersionUnknown, power == "AC" || power == "battery", let lidClosed else {
            return Words.checking
        }
        if power == "battery" { return tr("전원을 연결하세요", "Connect power") }
        if discharging { return Self.weakPower }
        if settingsError != nil { return tr("설정을 다시 고르세요", "Choose a setting again") }
        if externalHold && (lidClosed || !wantsHold) {
            return tr("다른 앱의 절전 방지를 끄세요", "Turn off the other app")
        }
        // Nothing keeps a closed Mac on while the service changes.
        if lidClosed, issue == nil, ["released", "off"].contains(phase) { return tr("덮개를 여세요", "Open the lid") }
        guard pendingSleepDisabled == nil, issue == nil,
            lidClosed ? (phase == "holding" && displaySettled) : ["holding", "released", "off"].contains(phase)
        else { return Words.checking }
        return nil
    }

    // MARK: Words

    static var on: String { tr("절전 방지 켜짐", "Keep Awake On") }
    private static var unknown: String { tr("상태를 알 수 없음", "Status Unknown") }
    private static var turningOn: String { tr("켜는 중", "Turning On") }
    private static var turningOff: String { tr("끄는 중", "Turning Off") }
    private static var notOn: String { tr("켜지 못함", "Couldn’t Turn On") }
    private static var notOff: String { tr("끄지 못함", "Couldn’t Turn Off") }
    static var screenMayTurnOff: String { tr("화면이 꺼질 수 있음", "Screen May Turn Off") }
    static var settingsUnreadable: String { tr("설정을 읽지 못함", "Settings Unreadable") }
    private static var sleepsClosed: String { tr("덮개를 닫으면 절전", "Sleeps when the lid closes") }
    private static var weakPower: String { tr("전원 연결됨 · 배터리는 줄어드는 중", "Plugged in, battery still draining") }

    /// Something other than plain on, off or a safety pause.
    var issue: String? {
        guard running else { return nil }
        if phase == "unknown-power" || (power != "AC" && power != "battery" && !protecting) { return Self.unknown }
        guard let sleepDisabled, !serviceVersionUnknown else { return Self.unknown }
        if wantsHold && !sleepDisabled { return refused ? Self.notOn : Self.turningOn }
        if sleepDisabled && pendingSleepDisabled == nil && owned == nil { return Self.unknown }
        if !wantsHold && sleepDisabled && !externalHold { return refused ? Self.notOff : Self.turningOff }
        if !displayHeld && (displayRequested ?? holding) {
            return Self.screenMayTurnOff
        }
        if displayHeld && displayRequested == false { return Self.turningOff }
        if settingsError != nil { return Self.settingsUnreadable }
        return nil
    }

    /// Why a safety stop holds back the choice, and what ends it. The service
    /// reports its stops in every mode; with nothing to hold back they change
    /// nothing for the user.
    var pause: (title: String, note: String)? {
        guard running, protecting, wanted else { return nil }
        switch phase {
        case "thermal":
            let cool = heatLimit - Choice.cooled
            // An older service may stop at another number.
            let known = !needsServiceUpdate
            let note =
                if known, let celsius, celsius >= cool {
                    tr("배터리 \(celsius)°C · \(cool)°C 미만이면 켜짐", "Battery \(celsius)°C · resumes below \(cool)°C")
                } else if overheated {
                    tr("macOS 과열 경고 · 끝나면 켜짐", "macOS heat warning · resumes after")
                } else if known, power == "battery", thermalPressure == 2 {
                    tr("macOS 발열 단계 2/4 · 1 이하면 켜짐", "macOS heat level 2 of 4 · resumes at 1")
                } else {
                    tr("온도가 내려가면 켜짐", "Resumes when it cools down")
                }
            return (SafetyStop.heat.title, note)
        case "battery-low":
            return (
                SafetyStop.battery.title,
                power == "AC"
                    ? tr(
                        "배터리 \(choice.floor)% 미만 · 충전이 시작되면 켜짐",
                        "Battery below \(choice.floor)% · resumes when charging")
                    : tr("배터리 \(choice.floor)% 미만 · 전원을 연결하면 켜짐", "Battery below \(choice.floor)% · plug in to resume")
            )
        default:
            let hours = choice.closedHours
            return (
                SafetyStop.time.title,
                tr("닫고 배터리로 \(hours)시간 · 덮개를 열면 켜짐", "\(hours) hr closed on battery · open to resume")
            )
        }
    }

    var title: String {
        if !installed { return tr("설치 필요", "Setup Needed") }
        if !fresh { return tr("다시 설치 필요", "Reinstall Needed") }
        if needsServiceUpdate { return tr("업데이트 필요", "Update Needed") }
        if let title = issue ?? pause?.title { return title }
        if wantsHold { return Self.on }
        return protecting || phase == "released" || phase == "off"
            ? tr("절전 방지 꺼짐", "Keep Awake Off") : Words.checking
    }

    /// One line on what changes the state in the title, or what to do.
    var summary: String {
        guard running, !needsServiceUpdate else { return tr("관리자 암호 한 번 입력", "Needs an admin password once") }
        if settingsError != nil { return tr("아래에서 다시 고르세요", "Choose again below") }
        if let issue {
            return issue == Self.notOn || issue == Self.notOff
                ? tr("macOS가 거부함 · 다시 시도하는 중", "macOS refused · trying again")
                : tr("잠시 기다려 주세요", "Just a moment")
        }
        if let pause { return pause.note }
        guard holding else {
            if wanted, !keepsAwake { return tr("덮개를 열면 켜짐", "Turns on when the lid opens") }
            if externalHold { return tr("다른 앱이 절전 방지 중", "Another app keeps it awake") }
            if clamshellSleeps == false { return tr("외장 화면 · 닫아도 켜짐", "External display: stays on") }
            guard choice.onPower else { return Self.sleepsClosed }
            return powerMuted
                ? tr("전원을 다시 연결하면 켜짐", "Turns on when plugged in again")
                : tr("전원을 연결하면 켜짐", "Turns on when plugged in")
        }
        if let clock { return tr("\(clock)까지 켜짐", "On until \(clock)") }
        if power == "AC" && discharging { return Self.weakPower }
        if let graceSeconds {
            let left = graceSeconds < 60 ? tr("\(graceSeconds)초", "\(graceSeconds) sec") : Self.countdown(graceSeconds)
            return tr("전원 끊김 · \(left) 뒤 꺼짐", "Power lost · off in \(left)")
        }
        if !choice.awakeClosed { return Self.sleepsClosed }
        return power == "AC"
            ? tr("덮개를 닫아도 켜짐", "Stays on with the lid closed")
            : tr("배터리 \(choice.floor)% 미만이면 중지", "Pauses below \(choice.floor)% battery")
    }

    /// What follows a timer; nil if external power keeps it on.
    func next(_ ending: Ending) -> Ending? {
        if choice.onPower, power != "battery" { return nil }
        return sleepsAtOnce ? .sleep : ending
    }

    /// When the timer ends, like “오후 3:20”. It never runs longer than a day.
    var clock: String? {
        choice.until.map(Self.time)
    }

    static func time(_ date: Date) -> String {
        var parts = Locale.Components(locale: .current)
        parts.languageComponents = .init(languageCode: Language.korean ? .korean : .english)
        parts.hourCycle = Locale.current.hourCycle
        return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(components: parts)))
    }

    /// “3:20:05”, or “20:05” within the last hour.
    static func countdown(_ seconds: Int) -> String {
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, two(seconds % 60))
        return hours > 0 ? "\(hours):\(two(minutes)):\(rest)" : "\(minutes):\(rest)"
    }

    /// “3시간 20분”.
    static func duration(_ minutes: Int) -> String {
        let (hours, rest) = (minutes / 60, minutes % 60)
        let parts = [
            hours > 0 ? tr("\(hours)시간", "\(hours)h") : nil, rest > 0 || hours == 0 ? tr("\(rest)분", "\(rest)m") : nil,
        ]
        return parts.compactMap { $0 }.joined(separator: " ")
    }

    var serviceAction: String? {
        if !installed { return tr("설치", "Install") }
        if !fresh { return tr("다시 설치", "Reinstall") }
        return needsServiceUpdate ? tr("업데이트", "Update") : nil
    }
}
