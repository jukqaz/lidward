// Sample states for the real panel and settings window.
import AppKit

enum Samples {
    static let holding = DaemonStatus(
        fresh: true, installed: true, phase: "holding", sleepDisabled: true, owned: true, power: "AC", battery: 80,
        lidClosed: false, clamshellSleeps: true, displayHeld: true, displayRequested: true,
        version: DaemonStatus.minimumServiceVersion, thermalPressure: 0,
        choice: Choice(onPower: true, lockOnOpen: true), charging: false, celsius: 31)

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

    static func timer(_ seconds: Int, picked: Int, _ s: inout MenuSnapshot) {
        s.secondsLeft = seconds
        s.lastTime = picked
        s.status.choice.until = Date(timeIntervalSinceNow: Double(seconds))
    }

    struct Item {
        let name: String
        let glyph: MenuBarIcon.Glyph
        let headline: String
        let note: String
        let state: MenuSnapshot

        init(
            _ name: String, _ glyph: MenuBarIcon.Glyph, _ headline: String, _ note: String,
            _ edit: (inout MenuSnapshot) -> Void = { _ in }
        ) {
            (self.name, self.glyph, self.headline, self.note) = (name, glyph, headline, note)
            state = Samples.snapshot(edit)
        }
    }

    private static let (on, off) = ("켜짐", "꺼짐")
    private static let stopped = "중지됨"
    private static let wait = "잠시 기다려 주세요"
    private static let password = "관리자 암호 한 번 입력"

    /// Every state a person can meet, with what it must look like and say. “#” is
    /// when the time ends.
    static var all: [Item] {
        [
            Item("power", .onPower, on, "덮개를 닫아도 켜짐"),
            Item("power-wait", .off, off, "전원을 연결하면 켜짐") {
                released(&$0)
                onBattery(&$0)
            },
            Item("power-cut", .onPower, "0:20", "전원 끊김 · 끝나면 꺼짐") {
                onBattery(&$0)
                ($0.status.lidClosed, $0.status.graceSeconds) = (true, 20)
            },
            Item("power-cut-long", .onPower, "4:12", "전원 끊김 · 끝나면 꺼짐") {
                onBattery(&$0)
                ($0.status.choice.powerWait, $0.status.graceSeconds) = (300, 252)
            },
            Item("power-off", .off, off, "전원을 다시 연결하면 켜짐") {
                released(&$0)
                $0.status.powerMuted = true
            },
            Item("open-only", .on, on, "덮개를 닫으면 절전") {
                ($0.status.choice.unlimited, $0.status.choice.awakeClosed) = (true, false)
            },
            Item("open-only-closed", .off, off, "덮개를 열면 켜짐") {
                released(&$0)
                ($0.status.lidClosed, $0.status.choice.unlimited, $0.status.choice.awakeClosed) = (true, true, false)
            },
            Item("unlimited", .on, on, "덮개를 닫아도 켜짐") { $0.status.choice.unlimited = true },
            Item("unlimited-battery", .on, on, "배터리 20% 미만이면 중지") {
                onBattery(&$0)
                $0.status.choice.unlimited = true
            },
            Item("off", .off, off, "덮개를 닫으면 절전") {
                released(&$0)
                $0.status.choice.onPower = false
            },
            Item("timer", .on, "42:18", "#에 꺼짐") {
                onBattery(&$0)
                timer(42 * 60 + 18, picked: 60, &$0)
            },
            Item("timer-long", .on, "3:58:07", "# 이후에도 켜짐") {
                timer(238 * 60 + 7, picked: 240, &$0)
            },
            Item("timer-off", .on, "1:59:48", "#에 꺼짐") {
                timer(2 * 3600 - 12, picked: 120, &$0)
                $0.status.choice.onPower = false
            },
            Item("timer-screen", .on, "11:59:59", "#에 화면 꺼짐") {
                onBattery(&$0)
                timer(12 * 3600 - 1, picked: 720, &$0)
                $0.options.ending = .screen
            },
            Item("timer-closed", .on, "0:09", "#에 절전") {
                onBattery(&$0)
                timer(9, picked: 30, &$0)
                $0.status.lidClosed = true
            },
            // The service notices the end up to a second later.
            Item("timer-over", .on, "0:00", "#에 꺼짐") {
                onBattery(&$0)
                timer(-1, picked: 60, &$0)
                $0.secondsLeft = nil
                $0.status.choice.onPower = false
            },
            // Set by the command line.
            Item("timer-other", .on, "8:00:00", "#에 꺼짐") {
                timer(8 * 3600, picked: 0, &$0)
                $0.status.choice.onPower = false
            },
            Item("heat", .pause, stopped, "배터리 46°C · 42°C 미만이면 켜짐") {
                paused("thermal", &$0)
                $0.status.celsius = 46
            },
            Item("heat-macos", .pause, stopped, "macOS 과열 경고 · 끝나면 켜짐") {
                paused("thermal", &$0)
                ($0.status.thermalPressure, $0.status.celsius) = (3, 41)
            },
            Item("heat-level", .pause, stopped, "macOS 발열 단계 2/4 · 1 이하면 켜짐") {
                paused("thermal", &$0)
                ($0.status.thermalPressure, $0.status.celsius) = (2, 38)
            },
            Item("low", .pause, stopped, "배터리 20% 미만 · 전원을 연결하면 켜짐") { paused("battery-low", &$0) },
            Item("low-weak", .pause, stopped, "배터리 20% 미만 · 충전이 시작되면 켜짐") {
                paused("battery-low", &$0)
                $0.status.power = "AC"
            },
            // Nothing is held back, so there is nothing to report.
            Item("low-off", .off, off, "덮개를 닫으면 절전") {
                paused("battery-low", &$0)
                ($0.status.choice.unlimited, $0.status.choice.onPower) = (false, false)
            },
            Item("low-power", .off, off, "전원을 연결하면 켜짐") {
                paused("battery-low", &$0)
                $0.status.choice.unlimited = false
            },
            Item("limit", .pause, stopped, "닫고 배터리로 4시간 · 덮개를 열면 켜짐") {
                paused("closed-limit", &$0)
            },
            Item("other", .alert, off, "다른 앱이 절전 방지 중") {
                released(&$0)
                $0.status.choice.onPower = false
                $0.status.sleepDisabled = true
            },
            Item("both", .onPower, on, "덮개를 닫아도 켜짐") { $0.status.owned = false },
            Item("display", .off, off, "외장 화면 · 닫아도 켜짐") {
                released(&$0)
                $0.status.choice.onPower = false
                $0.status.clamshellSleeps = false
            },
            Item("weak", .onPower, on, "전원 연결됨 · 배터리는 줄어드는 중") {
                $0.status.discharging = true
                $0.status.battery = 60
            },
            Item("install", .alert, "설치 필요", password) { $0.status = DaemonStatus() },
            Item("installing", .alert, "설치 필요", "설치 중") {
                $0.status = DaemonStatus()
                ($0.busy, $0.installing) = (true, true)
            },
            Item("silent", .alert, "다시 설치 필요", password) { $0.status.fresh = false },
            Item("old", .alertOn, "업데이트 필요", password) { $0.status.version = "0.10.1" },
            Item("old-battery", .alertOn, "업데이트 필요", "전원을 연결하세요") {
                onBattery(&$0)
                $0.status.version = "0.10.1"
            },
            Item("old-off", .alert, "업데이트 필요", password) {
                released(&$0)
                $0.status.version = "0.10.1"
            },
            Item("old-installing", .alertOn, "업데이트 필요", "설치 중") {
                $0.status.version = "0.10.1"
                ($0.busy, $0.installing) = (true, true)
            },
            Item("version", .alertOn, "상태를 알 수 없음", wait) { $0.status.version = nil },
            Item("owner", .alertOn, "상태를 알 수 없음", wait) { $0.status.owned = nil },
            Item("no-supply", .alertOn, "상태를 알 수 없음", wait) {
                $0.status.power = "unknown"
                $0.status.battery = nil
            },
            Item("unread", .alert, "상태를 알 수 없음", wait) { $0.status.sleepDisabled = nil },
            Item("starting", .alert, "켜는 중", wait) {
                $0.status.sleepDisabled = false
                $0.status.pendingSleepDisabled = true
            },
            Item("refused", .alert, "켜지 못함", "macOS가 거부함 · 다시 시도하는 중") {
                ($0.status.sleepDisabled, $0.status.refused) = (false, true)
            },
            Item("ending", .alert, "끄는 중", wait) {
                released(&$0)
                $0.status.sleepDisabled = true
                $0.status.pendingSleepDisabled = false
            },
            Item("left", .alert, "끄는 중", wait) {
                released(&$0)
                $0.status.sleepDisabled = true
                $0.status.owned = true
            },
            Item("lock", .alertOn, "화면이 꺼질 수 있음", wait) { $0.status.displayHeld = false },
            Item("file", .alertOn, "설정을 읽지 못함", "아래에서 다시 고르세요") { $0.status.settingsError = "bad" },
            Item("busy", .onPower, on, "덮개를 닫아도 켜짐") { $0.busy = true },
        ]
    }

    static func named(_ name: String) -> MenuSnapshot {
        guard let item = all.first(where: { $0.name == name }) else { fatalError("no sample \(name)") }
        return item.state
    }

    /// The settings window with real-looking content.
    static var settings: MenuSnapshot {
        snapshot {
            $0.status.celsiusMax = 46
            $0.options.wifiMinutes = 3
            $0.options.alerts = Alerts(paused: true, ending: 5, heat: 5)
            $0.options.countdown = true
            $0.others = ["/System/Applications/Music.app", "/usr/bin/caffeinate"]
            $0.updateNote = tr("최신 버전", "Up to date")
            let events: [(LogEvent.Kind, String, String, Double)] = [
                (.on, "켜짐", "Turned on", 40), (.power(connected: true), "전원 연결됨", "Plugged in", 40),
                (.woke, "깨어남 (7시간 32분 절전)", "Woke up (asleep 7h 32m)", 41),
                (.power(connected: false), "전원 끊김", "Unplugged", 495),
                (.display, "외장 화면 끊김", "External display disconnected", 496),
                (.lid(closed: true), "덮개 닫힘", "Lid closed", 498), (.off, "꺼짐", "Turned off", 500),
                (.paused(.heat), "발열로 중지됨", "Paused: Heat", 1500),
            ]
            $0.recent = .init(
                events: events.map {
                    LogEvent(date: Date(timeIntervalSinceNow: -$0.3 * 60), kind: $0.0, title: tr($0.1, $0.2))
                }, complete: true, usage: .init(closed: 403_500, battery: 4_800, pauses: [.heat: 1, .battery: 2]))
        }
    }
}
