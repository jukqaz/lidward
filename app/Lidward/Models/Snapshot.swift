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
    case share(Bool)
    case open(SystemPane)
    case settings(SettingsPane?)
}

enum Span: Hashable {
    case power
    case minutes(Int)

    var title: String {
        switch self {
        case .power: tr("If Plugged In", "전원 연결 동안")
        case .minutes(0): tr("No Limit", "무제한")
        case .minutes(let m): m % 60 == 0 ? tr("\(m / 60)h", "\(m / 60)시간") : tr("\(m)m", "\(m)분")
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
    var misplaced = false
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
    var canShare = false
    var shares = false
    var preparing = false
    var others: [String]? = []
    var recent: LogEvent.ReadResult?

    var glyph: MenuBarIcon.Glyph {
        if status.starting { return .off }
        if serviceStep != nil || status.issue != nil { return status.holding ? .alertOn : .alert }
        if status.pause != nil { return .pause }
        if status.holding { return byPower ? .onPower : .on }
        return status.externalHold ? .alert : .off
    }

    private var left: Int? { secondsLeft ?? status.choice.until.map { _ in 0 } }

    private var remaining: Int? { status.holding ? status.graceSeconds ?? left : nil }

    var countdown: String? { remaining.map(DaemonStatus.countdown) }

    var spokenCountdown: String {
        guard story.title.isEmpty else { return "" }
        let locale = Locale(identifier: Language.korean ? "ko" : "en")
        return remaining.map { Duration.seconds($0).formatted(.units(width: .wide).locale(locale)) } ?? ""
    }

    var story: (title: String, notes: [String]) {
        if let step = serviceStep {
            return (step.name, [step.note])
        }
        if let issue = status.issue { return (issue, [status.issueNote]) }
        if let pause = status.pause {
            let limit = status.choice.closedHours
            let title =
                switch status.phase {
                case "thermal":
                    if let celsius = status.celsius, celsius >= status.heatLimit - Choice.cooled {
                        tr("Paused at \(celsius)°C", "배터리 \(celsius)°C라 중지됨")
                    } else {
                        tr("Paused by heat", "발열로 중지됨")
                    }
                case "battery-low":
                    status.battery.map { tr("Paused at \($0)% battery", "배터리 \($0)%라 중지됨") }
                        ?? tr("Paused, battery unreadable", "배터리를 못 읽어 중지됨")
                default: tr("Paused after \(limit) hr closed", "닫은 지 \(limit)시간 지나 중지됨")
                }
            return (title, [pause.resume])
        }
        let charge = [status.charge].compactMap { $0 }
        if remaining != nil {
            if status.graceSeconds != nil { return ("", [tr("Unplugged, turning off", "전원이 끊겨 곧 꺼짐")]) }
            let end = status.clock ?? ""
            let after =
                switch status.next(options.ending) {
                case nil: tr("Stays on after \(end)", "\(end) 이후에도 켜짐")
                case .nothing: tr("Off at \(end)", "\(end)에 꺼짐")
                case .screen: tr("Screen off at \(end)", "\(end)에 화면 꺼짐")
                case .sleep: tr("Sleeps at \(end)", "\(end)에 절전")
                }
            return ("", [after] + charge)
        }
        let stays = tr("Stays on with the lid closed", "덮개를 닫아도 켜짐")
        let sleeps = tr("Sleeps when the lid closes", "덮개를 닫으면 절전")
        if status.holding {
            guard status.choice.awakeClosed else { return (sleeps, [tr("Stays on while open", "열어 둔 동안 켜짐")]) }
            if status.power == "AC" {
                return (stays, status.discharging ? [tr("Using more than it charges", "전원보다 많이 쓰는 중")] : [])
            }
            return (stays, charge + [tr("Pauses below \(status.choice.floor)%", "\(status.choice.floor)% 미만이면 중지")])
        }
        if status.externalHold { return (stays, [tr("Another app keeps it on", "다른 앱이 절전 방지 중")]) }
        if status.wanted, !status.keepsAwake { return (tr("Turns on when the lid opens", "덮개를 열면 켜짐"), []) }
        if status.clamshellSleeps == false { return (stays, [tr("External display connected", "외장 화면 연결됨")]) }
        guard status.choice.onPower else { return (sleeps, []) }
        return (
            sleeps,
            [
                status.powerMuted
                    ? tr("On when plugged in again", "전원을 다시 연결하면 켜짐") : tr("On when plugged in", "전원을 연결하면 켜짐")
            ]
        )
    }

    var spoken: String {
        let shown = [story.title] + story.notes
        let parts =
            if serviceStep != nil || status.issue != nil {
                shown
            } else if let pause = status.pause {
                [pause.title, pause.cause, pause.resume].compactMap { $0 }
            } else {
                [status.title] + shown
            }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var spokenInMenuBar: String {
        status.graceSeconds == nil || spokenCountdown.isEmpty ? spoken : spoken + ", " + spokenCountdown
    }

    var spokenInPanel: String {
        let lid =
            status.running ? status.lidClosed.map { $0 ? tr("Lid closed", "덮개 닫힘") : tr("Lid open", "덮개 열림") } : nil
        return [spoken, lid].compactMap { $0 }.joined(separator: ", ")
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
        if !brightnessAvailable { return tr("This screen’s brightness can’t be changed", "이 화면은 밝기 조절을 지원하지 않음") }
        return panel == .retrying ? tr("Trying to change the brightness again", "화면 밝기를 다시 조절하는 중") : nil
    }

    struct ServiceStep: Equatable {
        let name: String
        let action: String
        let note: String
        let enabled: Bool
    }

    var serviceStep: ServiceStep? {
        guard let action = status.serviceAction else { return nil }
        if installing {
            let note = tr("A few seconds after you enter the password", "암호를 입력하면 몇 초 안에 끝남")
            return ServiceStep(name: Words.installing, action: action, note: note, enabled: false)
        }
        if status.switchedOff {
            return ServiceStep(name: status.title, action: action, note: status.serviceNote, enabled: !busy)
        }
        let blocked = serviceAvailable ? nil : tr("Quit Lidward and open it again", "Lidward를 종료하고 다시 여세요")
        let wait = status.running ? status.serviceWaitReason : nil
        let move =
            misplaced && !status.installed
            ? tr("Move Lidward to Applications first to get updates", "업데이트를 받으려면 먼저 응용 프로그램 폴더로 옮기세요") : nil
        return ServiceStep(
            name: status.title, action: action, note: blocked ?? wait ?? move ?? status.serviceNote,
            enabled: !busy && blocked == nil && wait == nil && adminReady && !updateBusy)
    }
}
