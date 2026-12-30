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

    private static let wait = "Just a moment"
    private static let password = "Needs an admin password once"
    private static let installing = "A few seconds after you enter the password"

    static var all: [Item] {
        [
            Item("power", .onPower, "Stays on with the lid closed", ""),
            Item("power-wait", .off, "Sleeps when the lid closes", "On when plugged in") {
                released(&$0)
                onBattery(&$0)
            },
            Item("power-cut", .onPower, "0:20", "Unplugged, turning off") {
                onBattery(&$0)
                ($0.status.lidClosed, $0.status.graceSeconds) = (true, 20)
            },
            Item("power-cut-long", .onPower, "4:12", "Unplugged, turning off") {
                onBattery(&$0)
                ($0.status.choice.powerWait, $0.status.graceSeconds) = (300, 252)
            },
            Item("power-off", .off, "Sleeps when the lid closes", "On when plugged in again") {
                released(&$0)
                $0.status.powerMuted = true
            },
            Item("open-only", .on, "Sleeps when the lid closes", "Stays on while open") {
                ($0.status.choice.unlimited, $0.status.choice.awakeClosed) = (true, false)
            },
            Item("open-only-closed", .off, "Turns on when the lid opens", "") {
                released(&$0)
                ($0.status.lidClosed, $0.status.choice.unlimited, $0.status.choice.awakeClosed) = (true, true, false)
            },
            Item("unlimited", .on, "Stays on with the lid closed", "") { $0.status.choice.unlimited = true },
            Item("unlimited-battery", .on, "Stays on with the lid closed", "Battery 64%, 6h 12m, Pauses below 20%") {
                onBattery(&$0)
                $0.status.choice.unlimited = true
            },
            Item("off", .off, "Sleeps when the lid closes", "") {
                released(&$0)
                $0.status.choice.onPower = false
            },
            Item("timer", .on, "42:18", "Off at #, Battery 64%, 6h 12m") {
                onBattery(&$0)
                timer(42 * 60 + 18, picked: 60, &$0)
            },
            Item("timer-long", .on, "3:58:07", "Stays on after #") {
                timer(238 * 60 + 7, picked: 240, &$0)
            },
            Item("timer-off", .on, "1:59:48", "Off at #") {
                timer(2 * 3600 - 12, picked: 120, &$0)
                $0.status.choice.onPower = false
            },
            Item("timer-screen", .on, "11:59:59", "Screen off at #, Battery 64%, 6h 12m") {
                onBattery(&$0)
                timer(12 * 3600 - 1, picked: 720, &$0)
                $0.options.ending = .screen
            },
            Item("timer-closed", .on, "0:09", "Sleeps at #, Battery 64%, 6h 12m") {
                onBattery(&$0)
                timer(9, picked: 30, &$0)
                $0.status.lidClosed = true
            },
            Item("timer-over", .on, "0:00", "Off at #, Battery 64%, 6h 12m") {
                onBattery(&$0)
                timer(-1, picked: 60, &$0)
                $0.secondsLeft = nil
                $0.status.choice.onPower = false
            },
            Item("timer-other", .on, "8:00:00", "Off at #") {
                timer(8 * 3600, picked: 0, &$0)
                $0.status.choice.onPower = false
            },
            Item("heat", .pause, "Paused at 46°C", "Resumes below 42°C") {
                paused("thermal", &$0)
                $0.status.celsius = 46
            },
            Item("heat-macos", .pause, "Paused by heat", "Resumes when the warning ends") {
                paused("thermal", &$0)
                ($0.status.thermalPressure, $0.status.celsius) = (3, 41)
            },
            Item("heat-level", .pause, "Paused by heat", "Resumes at level 1") {
                paused("thermal", &$0)
                ($0.status.thermalPressure, $0.status.celsius) = (2, 38)
            },
            Item("low", .pause, "Paused at 19% battery", "Resumes when plugged in") { paused("battery-low", &$0) },
            Item("low-unread", .pause, "Paused, battery unreadable", "Resumes when plugged in") {
                paused("battery-low", &$0)
                $0.status.battery = nil
            },
            Item("low-weak", .pause, "Paused at 19% battery", "Resumes when charging starts") {
                paused("battery-low", &$0)
                $0.status.power = "AC"
            },
            Item("low-off", .off, "Sleeps when the lid closes", "") {
                paused("battery-low", &$0)
                ($0.status.choice.unlimited, $0.status.choice.onPower) = (false, false)
            },
            Item("low-power", .off, "Sleeps when the lid closes", "On when plugged in") {
                paused("battery-low", &$0)
                $0.status.choice.unlimited = false
            },
            Item("limit", .pause, "Paused after 4 hr closed", "Resumes when the lid opens") {
                paused("closed-limit", &$0)
            },
            Item("other", .alert, "Stays on with the lid closed", "Another app keeps it on") {
                released(&$0)
                $0.status.choice.onPower = false
                $0.status.sleepDisabled = true
            },
            Item("other-closed", .alert, "Stays on with the lid closed", "Another app keeps it on") {
                released(&$0)
                ($0.status.lidClosed, $0.status.sleepDisabled) = (true, true)
                ($0.status.choice.unlimited, $0.status.choice.awakeClosed) = (true, false)
            },
            Item("both", .onPower, "Stays on with the lid closed", "") { $0.status.owned = false },
            Item("display", .off, "Stays on with the lid closed", "External display connected") {
                released(&$0)
                $0.status.choice.onPower = false
                $0.status.clamshellSleeps = false
            },
            Item("weak", .onPower, "Stays on with the lid closed", "Using more than it charges") {
                $0.status.discharging = true
                $0.status.battery = 60
            },
            Item("install", .alert, "Setup Needed", password) { $0.status = DaemonStatus() },
            Item("install-elsewhere", .alert, "Setup Needed", "Move Lidward to Applications first to get updates") {
                ($0.status, $0.misplaced) = (DaemonStatus(), true)
            },
            Item("installing", .alert, "Installing", installing) {
                $0.status = DaemonStatus()
                ($0.busy, $0.installing) = (true, true)
            },
            Item("silent", .alert, "Reinstall Needed", password) { $0.status.fresh = false },
            Item("opening", .off, "Starting", "Just a moment") {
                ($0.status.fresh, $0.status.starting, $0.status.choice) = (false, true, Choice())
            },
            Item("switched-off", .alert, "Service Off", "Turn on both lidward items in Login Items") {
                ($0.status.fresh, $0.status.switchedOff) = (false, true)
            },
            Item("old", .alertOn, "Update Needed", password) { $0.status.version = "0.10.1" },
            Item("old-battery", .alertOn, "Update Needed", "Connect power") {
                onBattery(&$0)
                $0.status.version = "0.10.1"
            },
            Item("old-paused", .alert, "Update Needed", "Connect power") {
                paused("battery-low", &$0)
                $0.status.version = "0.10.1"
            },
            Item("old-off", .alert, "Update Needed", password) {
                released(&$0)
                $0.status.version = "0.10.1"
            },
            Item("old-installing", .alertOn, "Installing", installing) {
                $0.status.version = "0.10.1"
                ($0.busy, $0.installing) = (true, true)
            },
            Item("unread", .alert, "Status Unknown", wait) { $0.status.sleepDisabled = nil },
            Item("starting", .alert, "Turning On", wait) {
                $0.status.sleepDisabled = false
                $0.status.pendingSleepDisabled = true
            },
            Item("refused", .alert, "Couldn’t Turn On", "macOS refused, trying again") {
                ($0.status.sleepDisabled, $0.status.refused) = (false, true)
            },
            Item("ending", .alert, "Turning Off", wait) {
                released(&$0)
                $0.status.sleepDisabled = true
                $0.status.pendingSleepDisabled = false
            },
            Item("left", .alert, "Turning Off", wait) {
                released(&$0)
                $0.status.sleepDisabled = true
                $0.status.owned = true
            },
            Item("lock", .alertOn, "Screen May Turn Off", wait) { $0.status.displayHeld = false },
            Item("file", .alertOn, "Settings Unreadable", "Choose again below") { $0.status.settingsError = "bad" },
            Item("busy", .onPower, "Stays on with the lid closed", "") { $0.busy = true },
        ]
    }

    static func named(_ name: String) -> MenuSnapshot {
        guard let item = all.first(where: { $0.name == name }) else { fatalError("no sample \(name)") }
        return item.state
    }

    static var settings: MenuSnapshot {
        snapshot {
            $0.status.celsiusMax = 46
            $0.options.wifiMinutes = 3
            $0.options.alerts = Alerts(paused: true, ending: 5, heat: 5)
            $0.options.countdown = true
            $0.others = ["/System/Applications/Music.app", "/usr/bin/caffeinate"]
            $0.updateNote = tr("Up to date", "최신 버전")
            let events: [(LogEvent.Kind, String, Double)] = [
                (.on, tr("Turned on", "켜짐"), 40), (.power(connected: true), tr("Plugged in", "전원 연결됨"), 40),
                (.woke, tr("Woke up (asleep 7h 32m)", "깨어남 (7시간 32분 절전)"), 41),
                (.power(connected: false), tr("Unplugged", "전원 끊김"), 495),
                (.display, tr("External display disconnected", "외장 화면 끊김"), 496),
                (.lid(closed: true), tr("Lid closed", "덮개 닫힘"), 498), (.off, tr("Turned off", "꺼짐"), 500),
                (.paused, SafetyStop.heat.title, 1500),
            ]
            $0.recent = .init(
                events: events.map {
                    LogEvent(date: Date(timeIntervalSinceNow: -$0.2 * 60), kind: $0.0, title: $0.1)
                }, complete: true, usage: .init(closed: 403_500, battery: 4_800, pauses: 3))
        }
    }
}
