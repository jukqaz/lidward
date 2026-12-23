import Foundation

/// A safety stop. It has the same name in the panel, the notice and the log.
enum SafetyStop {
    case heat, battery, time

    var title: String {
        switch self {
        case .heat: tr("과열로 중지됨", "Paused: Too Hot")
        case .battery: tr("배터리 부족으로 중지됨", "Paused: Low Battery")
        case .time: tr("제한 시간이 지나 중지됨", "Paused: Time Limit")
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
            guard let thermalPressure, let battery else { return Self.checking }
            if !(0...2).contains(thermalPressure) { return tr("식을 때까지 대기 중", "Waiting to cool down") }
            if battery < 20 { return tr("배터리 20% 이상 필요", "Needs 20% battery") }
        }
        return nil
    }

    var updateWaitReason: String? {
        guard installed else { return tr("먼저 설치하세요", "Finish setup first") }
        guard running, !serviceVersionUnknown, power == "AC" || power == "battery", let lidClosed else {
            return Self.checking
        }
        if power == "battery" { return tr("전원을 연결하세요", "Connect power") }
        if discharging { return Self.weakPower }
        if settingsError != nil { return tr("설정을 다시 고르세요", "Choose a setting again") }
        if externalHold && (lidClosed || !wantsHold) {
            return tr("다른 앱의 절전 방지를 끄세요", "Turn off the other app")
        }
        guard pendingSleepDisabled == nil, issue == nil,
            lidClosed ? (phase == "holding" && displaySettled) : ["holding", "released", "off"].contains(phase)
        else { return Self.checking }
        return nil
    }

    // MARK: Words

    private static var checking: String { tr("확인 중", "Checking") }
    private static var unknown: String { tr("상태를 알 수 없음", "Status Unknown") }
    private static var turningOn: String { tr("켜는 중", "Turning On") }
    private static var turningOff: String { tr("끄는 중", "Turning Off") }
    static var screenMayTurnOff: String { tr("화면이 꺼질 수 있음", "Screen May Turn Off") }
    static var settingsUnreadable: String { tr("설정을 읽지 못함", "Settings Unreadable") }
    private static var weakPower: String { tr("전력 부족 · 배터리 줄어듦", "Weak power, battery draining") }

    /// Something other than plain on, off or a safety pause.
    var issue: String? {
        guard running else { return nil }
        if phase == "unknown-power" || (power != "AC" && power != "battery" && !protecting) { return Self.unknown }
        guard let sleepDisabled, !serviceVersionUnknown else { return Self.unknown }
        if wantsHold && !sleepDisabled { return Self.turningOn }
        if sleepDisabled && pendingSleepDisabled == nil && owned == nil { return Self.unknown }
        if !wantsHold && sleepDisabled && !externalHold { return Self.turningOff }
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
            return (SafetyStop.heat.title, tr("식으면 다시 켜짐", "Resumes when cool"))
        case "battery-low":
            return (
                SafetyStop.battery.title,
                power == "AC"
                    ? tr("충전되면 다시 켜짐", "Resumes when charged") : tr("전원을 연결하면 다시 켜짐", "Resumes when plugged in")
            )
        default:
            return (SafetyStop.time.title, tr("열거나 전원을 연결하면 다시 켜짐", "Open or plug in to resume"))
        }
    }

    var title: String {
        if !installed { return tr("설치 필요", "Setup Needed") }
        if !fresh { return tr("다시 설치 필요", "Reinstall Needed") }
        if needsServiceUpdate { return tr("업데이트 필요", "Update Needed") }
        if let title = issue ?? pause?.title { return title }
        if wantsHold { return tr("절전 방지 켜짐", "Keep Awake On") }
        return protecting || phase == "released" || phase == "off"
            ? tr("절전 방지 꺼짐", "Keep Awake Off") : Self.checking
    }

    /// One line on what changes the state in the title, or what to do.
    var summary: String {
        guard running, !needsServiceUpdate else { return tr("관리자 암호 한 번 입력", "Needs your password once") }
        if settingsError != nil { return tr("아래에서 다시 고르세요", "Choose again below") }
        if issue != nil { return tr("잠시 기다려 주세요", "Just a moment") }
        if let pause { return pause.note }
        guard holding else {
            if externalHold { return tr("다른 앱이 절전 방지 중", "Another app keeps it awake") }
            if clamshellSleeps == false { return tr("외장 화면 · 덮어도 켜짐", "External display: stays on") }
            guard choice.onPower || choice.others else { return tr("덮으면 절전", "Sleeps when closed") }
            if choice.others { return tr("트리거가 걸리면 켜짐", "Turns on with the next trigger") }
            return powerMuted
                ? tr("전원을 다시 연결하면 켜짐", "Turns on when plugged in again")
                : tr("전원을 연결하면 켜짐", "Turns on when plugged in")
        }
        if let clock { return tr("\(clock)까지 · 끝나면 \(next)", "Until \(clock) · then \(next)") }
        if power == "AC" && discharging { return Self.weakPower }
        if let graceSeconds {
            let left = Self.span(graceSeconds)
            return reason == "ac"
                ? tr("전원 끊김 · \(left) 뒤 꺼짐", "Power lost · off in \(left)")
                : tr("트리거 풀림 · \(left) 뒤 꺼짐", "Trigger ended · off in \(left)")
        }
        guard choice.unlimited else {
            let names = triggers.isEmpty && reason == "ac" ? [Trigger.Condition.power.title] : triggers
            guard let first = names.first else { return tr("트리거로 켜짐", "On by a trigger") }
            return names.count == 1
                ? tr("트리거 · \(first)", "Trigger · \(first)")
                : tr("트리거 · \(first) 외 \(names.count - 1)개", "Triggers · \(first) and \(names.count - 1) more")
        }
        return power == "AC"
            ? tr("해제할 때까지 켜짐", "On until you turn it off")
            : tr("배터리 \(choice.floor)%에서 중지", "Pauses at \(choice.floor)% battery")
    }

    /// Read after “then”, when a timer ends.
    var next: String {
        choice.onPower || choice.others ? tr("트리거에 따름", "as triggered") : tr("꺼짐", "off")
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

    /// “20초” or “5분”; a started minute counts.
    static func span(_ seconds: Int) -> String {
        seconds < 60 ? tr("\(seconds)초", "\(seconds) sec") : duration((seconds + 59) / 60)
    }

    /// “3시간 20분”.
    static func duration(_ minutes: Int) -> String {
        let (hours, rest) = (minutes / 60, minutes % 60)
        let parts = [
            hours > 0 ? tr("\(hours)시간", "\(hours) hr") : nil, rest > 0 ? tr("\(rest)분", "\(rest) min") : nil,
        ]
        return parts.compactMap { $0 }.joined(separator: " ")
    }

    var serviceAction: String? {
        if !installed { return tr("설치", "Install") }
        if !fresh { return tr("다시 설치", "Reinstall") }
        return needsServiceUpdate ? tr("업데이트", "Update") : nil
    }
}
