// Sample states for the real panel and settings window.
import AppKit

enum Samples {
    static let holding = DaemonStatus(
        fresh: true, installed: true, phase: "holding", sleepDisabled: true, owned: true, power: "AC", battery: 80,
        lidClosed: false, clamshellSleeps: true, displayHeld: true, displayRequested: true,
        version: DaemonStatus.minimumServiceVersion, thermalPressure: 0, reason: "ac",
        choice: Choice(onPower: true, lockOnOpen: true), charging: false, celsius: 31, watts: 19, chargerWatts: 94)

    static func snapshot(_ edit: (inout MenuSnapshot) -> Void = { _ in }) -> MenuSnapshot {
        var s = MenuSnapshot(status: holding, options: Options(idleMinutes: 5), login: true)
        edit(&s)
        return s
    }

    static func onBattery(_ s: inout MenuSnapshot) {
        s.status.power = "battery"
        s.status.discharging = true
        s.status.battery = 64
        s.status.minutes = 372
        s.status.watts = 8
    }

    static func released(_ s: inout MenuSnapshot) {
        s.status.phase = "released"
        s.status.sleepDisabled = false
        s.status.owned = false
        s.status.displayHeld = false
        s.status.displayRequested = false
    }

    static func paused(_ phase: String, _ s: inout MenuSnapshot) {
        onBattery(&s)
        released(&s)
        s.status.phase = phase
        s.status.choice.unlimited = true
        // Heat and the time limit stop only a closed Mac.
        if phase == "battery-low" { s.status.battery = 19 } else { s.status.lidClosed = true }
    }

    static func timer(_ minutes: Int, picked: Int, _ s: inout MenuSnapshot) {
        s.minutesLeft = minutes
        s.lastTime = picked
        s.status.reason = "timer"
        s.status.choice.until = Date(timeIntervalSinceNow: Double(minutes) * 60)
    }

    /// Power, video calls and working hours.
    static func others(_ s: inout MenuSnapshot) {
        s.status.choice.others = true
        for i in s.options.triggers.indices where ["meeting", "work"].contains(s.options.triggers[i].id) {
            s.options.triggers[i].on = true
        }
    }

    static func met(_ ids: String..., in s: inout MenuSnapshot) {
        others(&s)
        (s.status.met, s.status.reason) = (true, "trigger")
        s.status.triggers = ids.compactMap { id in
            id == "power" ? Trigger.Condition.power.title : Trigger.presets.first { $0.id == id }?.title
        }
    }

    struct Item {
        let name: String
        let sky: MenuSnapshot.Sky
        let glyph: MenuBarIcon.Glyph
        let title: String
        let note: String
        let state: MenuSnapshot

        init(
            _ name: String, _ sky: MenuSnapshot.Sky, _ glyph: MenuBarIcon.Glyph, _ title: String, _ note: String,
            _ edit: (inout MenuSnapshot) -> Void = { _ in }
        ) {
            (self.name, self.sky, self.glyph, self.title, self.note) = (name, sky, glyph, title, note)
            state = Samples.snapshot(edit)
        }
    }

    private static let (on, off) = ("절전 방지 켜짐", "절전 방지 꺼짐")
    private static let wait = "잠시 기다려 주세요"
    private static let password = "관리자 암호 한 번 입력"

    /// Every state a person can meet, with what it must look like and say.
    static var all: [Item] {
        [
            Item("power", .day, .on, on, "트리거 · 전원 연결"),
            Item("power-wait", .night, .off, off, "전원을 연결하면 켜짐") {
                released(&$0)
                onBattery(&$0)
            },
            Item("power-cut", .day, .on, on, "전원 끊김 · 20초 뒤 꺼짐") {
                onBattery(&$0)
                ($0.status.lidClosed, $0.status.graceSeconds) = (true, 20)
            },
            Item("power-off", .night, .off, off, "전원을 다시 연결하면 켜짐") {
                released(&$0)
                $0.status.powerMuted = true
            },
            Item("trigger", .day, .on, on, "트리거 · 화상 회의") {
                onBattery(&$0)
                met("meeting", in: &$0)
            },
            Item("triggers", .day, .on, on, "트리거 · 전원 연결 외 1개") { met("power", "meeting", in: &$0) },
            Item("trigger-ended", .day, .on, on, "트리거 풀림 · 5분 뒤 꺼짐") {
                onBattery(&$0)
                others(&$0)
                ($0.status.graceSeconds, $0.status.reason) = (290, "trigger")
            },
            Item("trigger-wait", .night, .off, off, "트리거가 걸리면 켜짐") {
                released(&$0)
                onBattery(&$0)
                others(&$0)
            },
            Item("unlimited", .day, .on, on, "해제할 때까지 켜짐") { $0.status.choice.unlimited = true },
            Item("unlimited-battery", .day, .on, on, "배터리 20%에서 중지") {
                onBattery(&$0)
                $0.status.choice.unlimited = true
            },
            Item("off", .night, .off, off, "덮으면 절전") {
                released(&$0)
                $0.status.choice.onPower = false
            },
            Item("timer", .day, .on, on, "42분 남음 · 끝나면 트리거에 따름") {
                onBattery(&$0)
                timer(42, picked: 60, &$0)
            },
            Item("timer-long", .day, .on, on, "3시간 58분 남음 · 끝나면 트리거에 따름") {
                timer(238, picked: 240, &$0)
            },
            Item("timer-off", .day, .on, on, "2시간 남음 · 끝나면 꺼짐") {
                timer(120, picked: 120, &$0)
                $0.status.choice.onPower = false
            },
            Item("heat", .cloudy, .alert, "과열로 중지됨", "식으면 다시 켜짐") {
                paused("thermal", &$0)
                ($0.status.thermalPressure, $0.status.celsius) = (3, 44)
            },
            Item("low", .cloudy, .alert, "배터리 부족으로 중지됨", "전원을 연결하면 다시 켜짐") { paused("battery-low", &$0) },
            Item("low-weak", .cloudy, .alert, "배터리 부족으로 중지됨", "충전되면 다시 켜짐") {
                paused("battery-low", &$0)
                $0.status.power = "AC"
            },
            // Nothing is held back, so there is nothing to report.
            Item("low-off", .night, .off, off, "덮으면 절전") {
                paused("battery-low", &$0)
                ($0.status.choice.unlimited, $0.status.choice.onPower) = (false, false)
            },
            Item("low-power", .night, .off, off, "전원을 연결하면 켜짐") {
                paused("battery-low", &$0)
                $0.status.choice.unlimited = false
            },
            Item("limit", .cloudy, .alert, "제한 시간이 지나 중지됨", "열거나 전원을 연결하면 다시 켜짐") {
                paused("closed-limit", &$0)
            },
            Item("other", .cloudy, .alert, off, "다른 앱이 절전 방지 중") {
                released(&$0)
                $0.status.choice.onPower = false
                $0.status.sleepDisabled = true
            },
            Item("both", .day, .on, on, "트리거 · 전원 연결") { $0.status.owned = false },
            Item("display", .night, .off, off, "외장 화면 · 덮어도 켜짐") {
                released(&$0)
                $0.status.choice.onPower = false
                $0.status.clamshellSleeps = false
            },
            Item("weak", .day, .on, on, "전력 부족 · 배터리 줄어듦") {
                $0.status.discharging = true
                $0.status.battery = 60
            },
            Item("install", .night, .alert, "설치 필요", password) { $0.status = DaemonStatus() },
            Item("installing", .night, .alert, "설치 필요", "설치 중") {
                $0.status = DaemonStatus()
                ($0.busy, $0.installing) = (true, true)
            },
            Item("silent", .night, .alert, "다시 설치 필요", password) { $0.status.fresh = false },
            Item("old", .day, .alert, "업데이트 필요", password) { $0.status.version = "0.6.0" },
            Item("old-battery", .day, .alert, "업데이트 필요", "전원을 연결하세요") {
                onBattery(&$0)
                $0.status.version = "0.6.0"
            },
            Item("version", .day, .alert, "상태를 알 수 없음", wait) { $0.status.version = nil },
            Item("owner", .day, .alert, "상태를 알 수 없음", wait) { $0.status.owned = nil },
            Item("power", .day, .alert, "상태를 알 수 없음", wait) {
                $0.status.power = "unknown"
                $0.status.battery = nil
            },
            Item("unread", .night, .alert, "상태를 알 수 없음", wait) { $0.status.sleepDisabled = nil },
            Item("starting", .night, .alert, "켜는 중", wait) {
                $0.status.sleepDisabled = false
                $0.status.pendingSleepDisabled = true
            },
            Item("ending", .night, .alert, "끄는 중", wait) {
                released(&$0)
                $0.status.sleepDisabled = true
                $0.status.pendingSleepDisabled = false
            },
            Item("left", .night, .alert, "끄는 중", wait) {
                released(&$0)
                $0.status.sleepDisabled = true
                $0.status.owned = true
            },
            Item("lock", .day, .alert, "화면이 꺼질 수 있음", wait) { $0.status.displayHeld = false },
            Item("file", .day, .alert, "설정을 읽지 못함", "아래에서 다시 고르세요") { $0.status.settingsError = "bad" },
            Item("busy", .day, .on, on, "트리거 · 전원 연결") { $0.busy = true },
        ]
    }

    static func named(_ name: String) -> MenuSnapshot {
        guard let item = all.first(where: { $0.name == name }) else { fatalError("no sample \(name)") }
        return item.state
    }

    /// The settings window with real-looking content.
    static var settings: MenuSnapshot {
        snapshot {
            others(&$0)
            $0.status.choice.linger = 300
            $0.status.choice.heatHot = .notify
            $0.options.wifi = true
            $0.options.notifyPause = true
            $0.options.countdown = true
            $0.others = ["/System/Applications/Music.app", "/usr/bin/caffeinate"]
            $0.updateNote = tr("최신 버전", "Up to date")
            let events: [(LogEvent.Kind, String, String, Double)] = [
                (.updated, "0.9.0 버전으로 업데이트", "Updated to 0.9.0", 40), (.on, "켜짐", "Turned on", 95),
                (.off, "꺼짐", "Turned off", 300), (.paused, "과열로 중지됨", "Paused: Too Hot", 1500),
            ]
            $0.recent = .init(
                events: events.map {
                    LogEvent(date: Date(timeIntervalSinceNow: -$0.3 * 60), kind: $0.0, title: tr($0.1, $0.2))
                }, complete: true)
        }
    }
}
