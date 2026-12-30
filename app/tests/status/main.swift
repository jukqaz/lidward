import Foundation

var failed = 0
func check(_ name: String, _ ok: Bool) {
    if !ok { failed += 1 }
    print("\(ok ? "PASS" : "FAIL")  \(name)")
}

let ready = DaemonStatus(
    fresh: true, installed: true, phase: "holding", sleepDisabled: true, owned: true, power: "AC", battery: 80,
    lidClosed: false, displayHeld: true, displayRequested: true, version: DaemonStatus.minimumServiceVersion,
    thermalPressure: 0, choice: Choice(onPower: true))

func status(_ change: (inout DaemonStatus) -> Void) -> DaemonStatus {
    var copy = ready
    change(&copy)
    return copy
}

check("confirmed hold", ready.holding && ready.title == "Keep Awake On" && ready.updateWaitReason == nil)
check("service absent", DaemonStatus().serviceAction == "Install" && !DaemonStatus().holding)
check("a silent service hides the old state", status { $0.fresh = false }.title == "Reinstall Needed")
let switchedOff = status { ($0.fresh, $0.switchedOff) = (false, true) }
check(
    "a service switched off in System Settings is turned on there, not reinstalled",
    switchedOff.title == "Service Off" && switchedOff.serviceAction == "System Settings" && !switchedOff.holding
        && switchedOff.updateWaitReason == "Turn on both lidward items in Login Items")
let pausing = status {
    $0.phase = "battery-low"
    $0.choice.unlimited = true
    $0.power = "battery"
    $0.pendingSleepDisabled = false
}
let starting = status { ($0.fresh, $0.starting) = (false, true) }
check(
    "a service that starts again with the app isn’t reinstalled",
    starting.title == "Starting" && starting.serviceAction == nil && !starting.canChoose)
let off = status {
    ($0.phase, $0.sleepDisabled, $0.choice) = ("released", false, Choice())
    ($0.displayHeld, $0.displayRequested) = (false, false)
}
check(
    "quitting asks only while something is on, paused or waits for power",
    !off.asksBeforeQuitting && ready.asksBeforeQuitting && pausing.asksBeforeQuitting
        && status { ($0.phase, $0.sleepDisabled, $0.power) = ("released", false, "battery") }.asksBeforeQuitting)
let old = status { ($0.version, $0.power) = ("0.10.1", "battery") }
check(
    "an older service needs its update, and can be turned off without it", old.needsServiceUpdate && old.canOnlyTurnOff)
check(
    "but only while it is on, and not a current one",
    !status { ($0.version, $0.phase, $0.sleepDisabled) = ("0.10.1", "released", false) }.canOnlyTurnOff
        && !ready.canOnlyTurnOff)
check(
    "a pause that will end by itself can be turned off too",
    status { ($0.version, $0.phase, $0.sleepDisabled) = ("0.10.1", "thermal", false) }.canOnlyTurnOff)
check("do not downgrade a newer service", !status { $0.version = "9.0.0" }.needsServiceUpdate)
let current = DaemonStatus.minimumServiceVersion
let pending = status {
    $0.sleepDisabled = false
    $0.pendingSleepDisabled = true
}
check("a request alone is not a confirmed hold", !pending.holding && pending.issue == "Turning On")
let refused = status {
    $0.sleepDisabled = false
    $0.refused = true
}
check(
    "a change macOS turned down doesn’t ask to wait",
    refused.title == "Couldn’t Turn On" && refused.issueNote.contains("refused"))
check("an earlier refusal says nothing about a hold that works", status { $0.refused = true }.title == ready.title)
let effective = status { $0.owned = false }
check(
    "effective external hold keeps display management without claiming ownership",
    effective.holding && effective.externalHold && effective.title == ready.title
        && effective.updateWaitReason == nil)
let foreign = status {
    $0.owned = false
    $0.phase = "released"
}
check(
    "external hold after release explains the conflict",
    !foreign.holding && foreign.externalHold && foreign.updateWaitReason == "Turn off the other app")
let overheated = status {
    $0.phase = "thermal"
    $0.sleepDisabled = false
    $0.displayRequested = false
    $0.displayHeld = false
}
check("heat has priority", overheated.title == "Paused: Heat" && overheated.issue == nil)
check(
    "the reason for a pause is known before the release is confirmed",
    pausing.title == "Turning Off" && pausing.pause?.title == "Paused: Low Battery"
        && pausing.pause?.cause == "Battery below 20%" && pausing.pause?.resume == "Resumes when plugged in")
check(
    "a safety stop pauses only what the user chose",
    [(false, "AC"), (true, "battery")].allSatisfy { trigger, power in
        status {
            ($0.phase, $0.choice.onPower, $0.power) = ("thermal", trigger, power)
            $0.sleepDisabled = false
            ($0.displayHeld, $0.displayRequested) = (false, false)
        }.pause == nil
    })
let releasing = status {
    $0.phase = "thermal"
    $0.pendingSleepDisabled = false
}
check("unconfirmed release", releasing.title == "Turning Off")
let failedDisplay = status { $0.displayHeld = false }
check("separate display failure", failedDisplay.holding && failedDisplay.title == "Screen May Turn Off")
let noPower = status { $0.power = "?" }
check("unknown power is not battery", noPower.title == "Status Unknown")
let closed = status { $0.lidClosed = true }
check("closed on AC with service and display holds", closed.updateWaitReason == nil && closed.serviceWaitReason == nil)
for (thermal, percent, ok) in [
    (0, 20, true), (2, 80, true), (3, 80, false), (4, 50, false),
    (nil, 80, false), (0, nil, false), (0, 19, false),
] as [(Int?, Int?, Bool)] {
    var s = closed
    s.thermalPressure = thermal
    s.battery = percent
    check(
        "service change requires confirmed safe readings",
        (s.serviceWaitReason == nil) == ok && s.updateWaitReason == nil)
}
var broken = status {
    $0.version = "0.10.1"
    $0.settingsError = "bad settings"
    $0.phase = "released"
    $0.owned = false
    $0.sleepDisabled = false
    $0.displayRequested = false
    $0.displayHeld = false
}
check(
    "an older service with unreadable settings can be updated, but not hide it",
    broken.serviceWaitReason == nil && broken.updateWaitReason != nil && broken.issue != nil)
for change in [
    { $0.lidClosed = true }, { $0.lidClosed = nil }, { $0.power = "battery" },
    { $0.discharging = true }, { $0.pendingSleepDisabled = false },
    { $0.version = DaemonStatus.minimumServiceVersion }, { $0.displayRequested = true },
] as [(inout DaemonStatus) -> Void] {
    var s = broken
    change(&s)
    check("other conditions still prevent repair", s.serviceWaitReason != nil)
}
check(
    "battery advice does not require opening the lid",
    status {
        $0.lidClosed = true
        $0.power = "battery"
    }.updateWaitReason == "Connect power")
let docked = status {
    ($0.lidClosed, $0.clamshellSleeps, $0.phase) = (true, false, "released")
    ($0.sleepDisabled, $0.owned, $0.displayHeld, $0.displayRequested) = (false, false, false, false)
}
check("closed and off it says what the update waits for", docked.updateWaitReason == "Open the lid")
let blocked = [
    DaemonStatus(), status { $0.fresh = false }, noPower, status { $0.lidClosed = nil },
    status {
        $0.lidClosed = true
        $0.owned = false
    },
    status { $0.power = "battery" }, status { $0.discharging = true },
    status { $0.settingsError = "malformed" }, status { $0.sleepDisabled = nil }, status { $0.phase = "thermal" },
    status { $0.pendingSleepDisabled = false }, pending, foreign, releasing, failedDisplay,
]
let left = status {
    ($0.lidClosed, $0.choice.display) = (true, false)
    ($0.displayHeld, $0.displayRequested) = (false, false)
}
check("a display left to macOS is settled", left.displaySettled && left.updateWaitReason == nil && left.issue == nil)
check("all \(blocked.count) unsettled states defer replacement", blocked.allSatisfy { $0.updateWaitReason != nil })

func line(_ event: String, _ second: Int, message: String = "private raw data") -> String {
    let time = String(format: "%02d:%02d", second / 60, second % 60)
    return #"{"timestamp":"2026-12-01T01:\#(time).100Z","event":"\#(event)","message":"\#(message)"}"#
}
let many = (0..<150).map { line($0 % 2 == 0 ? "holding" : "released", $0) }.joined(separator: "\n")
let logs = LogEvent.read(many)
check(
    "only the latest changes, newest first",
    logs.complete && logs.events.count == LogEvent.limit && logs.events.first?.title == "Turned off")
check("no raw output on screen", logs.events.allSatisfy { !$0.title.contains("private") })
let repeated = ["holding", "start", "holding", "power", "holding"].enumerated().map { line($1, $0) }
check(
    "a restarted service is not a new change",
    LogEvent.read(repeated.joined(separator: "\n")).events.map(\.title) == ["Turned on"])
let pauses = LogEvent.read(
    [
        line("holding", 1), line("battery_low", 2), line("released", 3),
        line("battery_low", 20, message: "battery is safe again"), line("holding", 21), line("released", 40),
        line("battery_low", 50), line("battery_low", 55, message: "battery is safe again"),
    ].joined(separator: "\n"))
check(
    "a pause explains why it turned off, and only then",
    pauses.events.map(\.title) == ["Turned off", "Turned on", "Paused: Low Battery", "Turned on"])
let unreadPause = [
    line("holding", 1), line("battery_low", 2).replacing("{", with: #"{"pct":-1,"#), line("released", 3),
]
check(
    "a pause without a battery level is called that in the log too",
    LogEvent.read(unreadPause.joined(separator: "\n")).events.map(\.title)
        == ["Paused: Battery Unreadable", "Turned on"])
let folded = LogEvent.read([line("sleep", 7), line("sleep", 6), line("system_sleep", 8)].joined(separator: "\n"))
check("a request to sleep isn’t sleep yet", folded.events.map(\.title) == ["Woke up", "Asked to sleep"])
let tie = LogEvent.read([line("released", 2), line("holding", 2)].joined(separator: "\n"))
check("keep original sequence for equal timestamps", tie.events.map(\.title) == ["Turned on", "Turned off"])
func moment(_ event: String, _ minute: Int, _ phase: String, _ power: String, _ lid: String, slept: Int = 0) -> String {
    let time = String(format: "%02d:%02d", 1 + minute / 60, minute % 60)
    return #"{"timestamp":"2026-12-01T\#(time):00.000Z","event":"\#(event)","message":"","phase":"\#(phase)","#
        + #""power":"\#(power)","lid":"\#(lid)","slept_s":\#(slept)}"#
}
func titles(_ lines: [String]) -> [String] { LogEvent.read(lines.joined(separator: "\n")).events.map(\.title) }
func displays(_ minute: Int, _ count: Int) -> String {
    moment("displays", minute, "", "", "").replacingOccurrences(
        of: #""event""#, with: #""by":"app","external":\#(count),"event""#)
}
let trip = [
    moment("holding", 0, "holding", "AC", "open"), displays(1, 1), moment("changed", 5, "holding", "AC", "closed"),
    moment("changed", 9, "holding", "battery", "closed"), moment("released", 10, "released", "battery", "closed"),
    displays(11, 0), moment("system_sleep", 40, "", "", "", slept: 1_700),
    moment("changed", 41, "holding", "AC", "closed"), moment("snapshot", 45, "holding", "AC", "closed"),
    displays(46, 0), moment("changed", 47, "holding", "AC", "open"),
]
check(
    "lid, power, displays and real sleep are in the list, each once",
    titles(trip) == [
        "Lid opened", "Plugged in", "Woke up (asleep 28m)", "External display disconnected", "Turned off", "Unplugged",
        "Lid closed", "Turned on",
    ])
check(
    "a reading that is missing for a moment is no change",
    titles([
        moment("changed", 0, "holding", "AC", "open"), moment("changed", 1, "holding", "unknown", "unknown"),
        moment("changed", 2, "holding", "AC", "open"),
    ]).isEmpty)
func woke(_ minute: Int, _ slept: Int) -> String { moment("system_sleep", minute, "", "", "", slept: slept * 60) }
check(
    "a night with moments awake is one sleep, a morning awake is not",
    titles([woke(60, 55), woke(121, 60), woke(300, 120)]) == ["Woke up (asleep 2h)", "Woke up (asleep 1h 55m)"])
func usage(_ lines: [String], minute: Int) -> (closed: Int, battery: Int, pauses: Int) {
    let now = ISO8601DateFormatter().date(from: "2026-12-01T01:00:00Z") ?? .distantPast
    let u = LogEvent.read(lines.joined(separator: "\n"), now: now.addingTimeInterval(Double(minute * 60))).usage
    return (Int(u.closed / 60), Int(u.battery / 60), u.pauses)
}
let day = [
    moment("holding", 0, "holding", "AC", "open"), moment("changed", 5, "holding", "AC", "closed"),
    moment("snapshot", 15, "holding", "AC", "closed"), moment("changed", 25, "holding", "battery", "closed"),
    moment("thermal", 30, "thermal", "battery", "closed"), moment("released", 30, "thermal", "battery", "closed"),
    moment("snapshot", 45, "thermal", "battery", "closed"),
]
check("the week adds up", usage(day, minute: 60) == (25, 5, 1))
check(
    "it counts up to now, but not hours without a line",
    usage(Array(day.prefix(4)), minute: 35) == (30, 10, 0)
        && usage(Array(day.prefix(4)), minute: 600) == (40, 20, 0))
check(
    "neither sleep nor a stopped service counts",
    usage(
        [
            moment("holding", 0, "holding", "AC", "closed"),
            moment("system_sleep", 15, "holding", "AC", "closed", slept: 600), line("stop", 0),
        ].map { $0.replacingOccurrences(of: "01:00:00.100", with: "01:20:00.000") }, minute: 90) == (10, 0, 0))
check(
    "the time before a long sleep counts",
    usage(
        [
            moment("snapshot", 0, "holding", "AC", "closed"),
            moment("system_sleep", 40, "holding", "AC", "closed", slept: 1800),
        ], minute: 40) == (10, 0, 0))
func flagged(_ event: String, _ minute: Int, _ phase: String, sd: Int) -> String {
    moment(event, minute, phase, "battery", "closed").replacingOccurrences(
        of: #""event""#, with: #""sd":"\#(sd)","event""#)
}
let requested = flagged("holding", 0, "holding", sd: 0)
check("nor does a hold that macOS turned down", usage([requested], minute: 10) == (0, 0, 0))
check(
    "a request is on only once macOS says so",
    titles([requested]).isEmpty && titles([requested, flagged("snapshot", 5, "holding", sd: 0)]).isEmpty
        && titles([requested, flagged("changed", 1, "holding", sd: 1)]) == ["Turned on"]
        && titles([requested, flagged("released", 1, "released", sd: 0), flagged("changed", 2, "released", sd: 1)])
            == ["Turned off"]
)
check(
    "so is one after another app turned it off",
    titles([flagged("holding", 0, "holding", sd: 1), flagged("conflict", 20, "holding", sd: 0)]) == ["Turned on"]
        && titles([flagged("conflict", 20, "holding", sd: 0), flagged("changed", 21, "holding", sd: 1)])
            == ["Turned on again after another app"]
)
check(
    "a stop that changed nothing isn’t counted",
    usage([line("battery_low", 1), line("closed_limit", 2)], minute: 5).pauses == 0)
func stopped(_ minute: Int, restarts: Bool) -> String {
    moment("stop", minute, "holding", "battery", "closed").replacingOccurrences(
        of: #""event""#, with: #""restarts":\#(restarts),"event""#)
}
let held = flagged("holding", 0, "holding", sd: 1)
let resumed = [flagged("snapshot", 30, "holding", sd: 0), flagged("changed", 30, "holding", sd: 1)]
check(
    "switching the service off and on is off and on",
    titles([held, stopped(10, restarts: false)]) == ["Turned off", "Turned on"]
        && titles([held, stopped(10, restarts: false)] + resumed) == ["Turned on", "Turned off", "Turned on"])
check("restarting it is neither", titles([held, stopped(10, restarts: true)] + resumed) == ["Turned on"])
let week = (0..<3_000).map { moment("snapshot", $0 % 1_200, "holding", "AC", "closed") }.joined(separator: "\n")
let reading = Date()
_ = LogEvent.read(week)
check("a week of the log reads in a moment", Date().timeIntervalSince(reading) < 1)
func started(_ version: String, _ second: Int) -> String {
    line("start", second).replacingOccurrences(of: #""event""#, with: #""version":"\#(version)","event""#)
}
let versions = [started("0.6.0", 1), started("0.6.0", 2), started("0.7.0", 3), started("private", 4)]
check(
    "only a new version of the service is worth a line",
    LogEvent.read(versions.joined(separator: "\n")).events.map(\.title) == ["Updated to 0.7.0"])
check(
    "empty logs are distinct from failure", LogEvent.read("").complete && !LogEvent.read("", commandOK: false).complete)
let partial = LogEvent.read(line("holding", 1) + "\nmalformed")
check("partial output is visible and marked", !partial.complete && partial.events.count == 1)
check(
    "routine samples are hidden",
    ["changed", "snapshot", "conditions", "stop"].allSatisfy {
        LogEvent.read(line($0, 0)).events.isEmpty
    })

let pmset = [
    "2026-12-01 09:59:00 +0900 Sleep               \tEntering Sleep state due to 'Idle Sleep'",
    "2026-12-01 10:00:30 +0900 Sleep               \tEntering Sleep state due to 'Clamshell Sleep':Using Batt (Charge:80%) 121 secs  ",
    "2026-12-01 10:00:31 +0900 Wake Requests       \t[process=Private request=Maintenance]",
    "2026-12-01 10:00:32 +0900 Assertions          \tPID 1(Private) Created PreventUserIdleSystemSleep",
    "2026-12-01 10:02:31 +0900 DarkWake            \tDarkWake from Deep Idle [CDNP] : due to USB-C_plug",
    "Time stamp                Domain              \tMessage",
]
let oneOClock = ISO8601DateFormatter().date(from: "2026-12-01T01:00:00Z") ?? .distantPast
let home = NSHomeDirectory()
func crash(_ signingID: String, _ time: String = "2026-12-01 10:01:00.00 +0900", kind: String = "309") -> String {
    #"{"app_name":"Lidward","timestamp":"\#(time)","app_version":"0.18.1","bug_type":"\#(kind)","os_version":"macOS 27.3"}"#
        + "\n"
        + #"{"procName":"Lidward","codeSigningID":"\#(signingID)","crashReporterKey":"Private","#
        + #""exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},"faultingThread":1,"#
        + #""asi":{"libswiftCore.dylib":["Fatal error: no file \#(home)/a"]},"threads":[{"frames":[]},{"frames":["#
        + #"{"imageOffset":11,"imageIndex":0},{"imageOffset":22,"symbol":"start","imageIndex":1},"#
        + #"{"imageOffset":33,"symbol":"Private","imageIndex":2}]}],"usedImages":["#
        + #"{"name":"Lidward","path":"/Applications/Lidward.app/Contents/MacOS/Lidward"},{"name":"dyld","path":"/usr/lib/dyld"},"#
        + #"{"name":"Private","path":"/Library/Private"}]}"#
}
let ours = "io.github.jukqaz.lidward.app"
let crashed = CrashReports.line(crash(ours), since: oneOClock) ?? ""
let fields = try? JSONSerialization.jsonObject(with: Data(crashed.utf8)) as? [String: Any]
check(
    "a crash becomes one line with its cause and place, and no names",
    fields?["message"] as? String == "EXC_BREAKPOINT SIGTRAP: Fatal error: no file ~/a"
        && fields?["frames"] as? [String] == ["Lidward 11", "dyld 22 start", "? 33"]
        && fields?["version"] as? String == "0.18.1" && !crashed.contains("Private"))
check(
    "crashes of test builds, older crashes and other reports are left out",
    [crash("lidward-55554944"), crash(ours, "2026-12-01 09:59:00.00 +0900"), crash(ours, kind: "298"), "{}"]
        .allSatisfy { CrashReports.line($0, since: oneOClock) == nil })
func export(_ log: [String], ok: Bool = true, macOS: Bool = true) -> [String] {
    LogExport.text(
        .init(ok: ok, output: log.joined(separator: "\n")),
        macOS: .init(ok: macOS, output: macOS ? pmset.joined(separator: "\n") : "no answer within 30.0 s"),
        crashes: [crashed], since: oneOClock
    ).split(separator: "\n").map(String.init)
}
let exported = export([line("holding", 10), "not a line in \(home)/Apps", line("released", 40)])
check(
    "an exported log has macOS’s sleep and crashes between Lidward’s lines, and nobody’s name",
    exported.map { text in
        let fields = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        return fields.map { "\($0["by"] ?? "-") \($0["event"] ?? "")" } ?? text
    } == ["- holding", "not a line in ~/Apps", "macos Sleep", "- released", "macos crash", "macos DarkWake"]
        && !exported.joined().contains("Private"))
check(
    "an exported log still reads like the log",
    LogEvent.read(exported.joined(separator: "\n")).events.map(\.title) == ["Turned off", "Turned on"])
func missing(_ lines: [String]) -> [String] {
    lines.compactMap { text in
        let fields = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: String]
        return fields?["event"] == "export" && fields?["level"] == "WARN" ? fields?["message"] : nil
    }
}
check(
    "an exported log says what it lacks",
    missing(exported).isEmpty && missing(export([line("holding", 10)], ok: false)) == ["part of the log is missing"]
        && missing(export([line("holding", 10)], macOS: false)) == ["what macOS noted about sleep is missing"])
check("its name has a day and ends in .log", LogExport.fileName.wholeMatch(of: #/Lidward \d{4}-\d\d-\d\d\.log/#) != nil)

var trace = Trace<Int>()
let begin = ContinuousClock.now
func due(_ state: Int, _ seconds: Double) -> Int? { trace.due(state, now: begin.advanced(by: .seconds(seconds))) }
check("nothing changed yet, so nothing to trace", due(1, 0) == nil && due(1, 5) == nil)
check(
    "a change is traced closely, then less and less, and ends",
    (0..<300).compactMap { due(2, 10 + Double($0) * 1.02) } == [0, 1, 3, 5, 10, 15, 20, 30, 60, 120])
check(
    "the next change starts again, and what was missed is one line",
    [due(1, 400), due(1, 401), due(3, 402), due(3, 417), due(3, 418), due(3, 422)] == [0, 1, 0, 15, nil, 20])

let settingsFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
if mkfifo(settingsFile.path, 0o600) != 0 { fatalError("fixture") }
check("never block the menu on a pipe", !DaemonStatus.load(path: settingsFile.path, cliPath: settingsFile.path).fresh)
try FileManager.default.removeItem(at: settingsFile)
var report: [String: Any] = [
    "pid": Int(getpid()), "dry_run": false, "updated_at": Date().timeIntervalSince1970,
    "discharging": false, "power": "AC", "phase": "holding", "display_held": true, "lid_closed": false,
    "sleep_disabled": true, "owned": true, "battery_percent": 80, "version": current,
]
func loadReport() throws -> DaemonStatus {
    try JSONSerialization.data(withJSONObject: report).write(to: settingsFile, options: .atomic)
    return DaemonStatus.load(path: settingsFile.path, cliPath: settingsFile.path)
}
check("valid live report", try (loadReport().updateWaitReason == nil))
check(
    "a running service needs no link to its command",
    DaemonStatus.load(path: settingsFile.path, cliPath: settingsFile.path + ".missing").running)
let limits = try [0, 1].map { over in
    var data = try JSONSerialization.data(withJSONObject: report)
    data.append(Data(repeating: 32, count: 128 * 1024 + over - data.count))
    try data.write(to: settingsFile)
    return DaemonStatus.load(path: settingsFile.path, cliPath: settingsFile.path).fresh
}
check("reject oversized data", limits == [true, false])
report["owned"] = false
check("load external owner", try loadReport().externalHold)
report["owned"] = true
report["clamshell_sleeps"] = false
report["grace_remaining_s"] = 12
report["power_muted"] = true
report["closed_min"] = 30
let saved: [String: Any] = [
    "until": 1_800_000_000, "off_at": 7, "unlimited": true, "on_power": true, "awake_closed": false,
    "display": false, "lock_on_open": true, "heat_stop": 42, "power_wait": 45,
    "battery_floor": 35, "closed_hours": 0,
]
report["conditions"] = saved
report["readings"] = [
    "charging": true, "minutes": NSNull(), "celsius": 31, "celsius_max": 46,
]
let chosen = try loadReport()
check(
    "read the measurements",
    chosen.charging == true && chosen.minutes == nil && chosen.celsius == 31 && chosen.celsiusMax == 46)
let everything = Choice(
    until: Date(timeIntervalSince1970: 1_800_000_000), unlimited: true, onPower: true, awakeClosed: false,
    lockOnOpen: true, display: false, heat: 42, powerWait: 45, floor: 35,
    closedHours: 0)
check("read every option", chosen.choice == everything)
check(
    "read the state behind it",
    chosen.graceSeconds == 12 && chosen.powerMuted && chosen.offAt == 7
        && chosen.closedMinutes == 30 && chosen.clamshellSleeps == false)
report["readings"] = "?"
report["grace_remaining_s"] = NSNull()
check("measurements may be missing", try loadReport().celsius == nil && loadReport().graceSeconds == nil)
report.removeValue(forKey: "conditions")
check("nor does a report without them have any", try loadReport().choice == Choice())
let link = settingsFile.appendingPathExtension("alias")
try FileManager.default.createSymbolicLink(at: link, withDestinationURL: settingsFile)
check("do not follow a status link", !DaemonStatus.load(path: link.path, cliPath: settingsFile.path).fresh)
try FileManager.default.removeItem(at: link)
report["updated_at"] = Date().timeIntervalSince1970 - 40
check("stale report", try !loadReport().running)
report["updated_at"] = Date().timeIntervalSince1970
report["dry_run"] = true
check("test report cannot authorize an update", try !loadReport().running)
report.removeValue(forKey: "dry_run")
check("incomplete report is not live", try !loadReport().running)
report["dry_run"] = false
report["pid"] = 0
check("no live service without an identity", try !loadReport().running)
let stopped = try Process.run(URL(fileURLWithPath: "/usr/bin/true"), arguments: [])
stopped.waitUntilExit()
report["pid"] = Int(stopped.processIdentifier)
check("a recent report from a stopped service is not live", try !loadReport().running)
report["pid"] = Int(getpid())
try FileManager.default.removeItem(at: settingsFile)

func wanted(_ choice: Choice, muted: Bool = false) -> [Bool] {
    ["AC", "battery", "?"].map { power in
        status { ($0.choice, $0.power, $0.powerMuted) = (choice, power, muted) }.wanted
    }
}
check("nothing chosen", wanted(Choice()) == [false, false, false])
check("power", wanted(Choice(onPower: true)) == [true, false, true])
check("power waits after off", wanted(Choice(onPower: true), muted: true) == [false, false, false])
check(
    "by hand it needs no power",
    [Choice(until: Date(timeIntervalSinceNow: 60)), Choice(unlimited: true)].allSatisfy {
        $0.manual && wanted($0) == [true, true, true] && wanted($0, muted: true) == [true, true, true]
    })
check("a short power cut is not the end", status { ($0.power, $0.graceSeconds) = ("battery", 12) }.wanted)
check(
    "closing the lid ends it only if chosen",
    [(true, true, true), (false, true, false), (false, false, true)].allSatisfy { stays, clamshell, expected in
        status { ($0.choice.awakeClosed, $0.lidClosed, $0.clamshellSleeps) = (stays, true, clamshell) }.keepsAwake
            == expected
    })
var draining = status {
    $0.choice.unlimited = true
    $0.power = "battery"
    $0.discharging = true
    $0.battery = 35
    $0.choice.floor = 35
}
check("a cutoff at the battery level still holds", draining.keepsAwake)
draining.choice.floor = 40
check("raising the cutoff above the battery level ends the hold", !draining.keepsAwake)

let bagged = status {
    ($0.lidClosed, $0.power, $0.closedMinutes, $0.choice.unlimited) = (true, "battery", 100, true)
}
for (hours, stays) in [(4, true), (2, true), (1, false), (0, true)] {
    var s = bagged
    s.choice.closedHours = hours
    check("a limit of \(hours) h after 100 min", s.keepsAwake == stays)
}

let now = Date()
func secondsLeft(_ seconds: Double) -> Int? {
    status { $0.choice.until = now.addingTimeInterval(seconds) }.secondsLeft(at: now)
}
check(
    "a started second still counts",
    secondsLeft(0.4) == 1 && secondsLeft(60) == 60 && secondsLeft(60.5) == 61 && secondsLeft(0) == nil
        && secondsLeft(-5) == nil
)
check(
    "a countdown to the second",
    [9, 60, 754, 3599, 3600, 43_200].map(DaemonStatus.countdown) == [
        "0:09", "1:00", "12:34", "59:59", "1:00:00", "12:00:00",
    ])
check(
    "durations read naturally",
    [1, 60, 61, 240].map(DaemonStatus.duration) == ["1m", "1h", "1h 1m", "4h"])
check(
    "closing the lid matters only without an external display",
    closed.sleepsAtOnce && !ready.sleepsAtOnce
        && !status {
            $0.lidClosed = true
            $0.clamshellSleeps = false
        }.sleepsAtOnce)

func level(_ percent: Int, _ minutes: Int?, charging: Bool = false, on power: String = "battery") -> String? {
    status { ($0.battery, $0.minutes, $0.charging, $0.power) = (percent, minutes, charging, power) }.charge
}
check(
    "the battery is worth a line only while it drains",
    level(19, 200) == "Battery 19%, 3h 20m" && level(64, nil) == "Battery 64%" && level(64, 65, on: "AC") == nil)
check("the time to a full battery is not the time left", level(64, 65, charging: true) == "Battery 64%")

let start = ContinuousClock.now
var next = ready.choice
next.onPower = false
var confirmed = ready
confirmed.choice = next
var waiting = PendingChoice()
check("nothing pending", waiting.shown(over: ready, now: start) == ready)
waiting.set(next, now: start)
let optimistic = waiting.shown(over: ready, now: start.advanced(by: .seconds(1)))
check("show the choice, keep the reported hold", !optimistic.choice.onPower && optimistic.holding)
check("give up after five seconds", waiting.shown(over: ready, now: start.advanced(by: .seconds(5))).choice.onPower)
waiting.set(next, now: start)
_ = waiting.shown(over: confirmed, now: start)
check("a confirmed choice stops overriding", waiting.shown(over: ready, now: start).choice.onPower)
waiting.set(ready.choice, muted: true, now: start)
check("off shows at once, too", !waiting.shown(over: ready, now: start).wanted)
_ = waiting.shown(over: status { $0.powerMuted = true }, now: start)
check("until the service agrees", waiting.shown(over: ready, now: start).wanted)
next.until = now
var close = next
close.until = now.addingTimeInterval(9)
check("the service may round the end of a timer", next.matches(close))
close.until = now.addingTimeInterval(60)
check("another timer is another choice", !next.matches(close))

check("nothing to send", Choice().arguments(from: Choice()).isEmpty)
check(
    "a time, no limit and the end of both",
    Choice(until: now.addingTimeInterval(1800)).arguments(from: Choice(), now: now) == ["--for", "1800s"]
        && Choice(unlimited: true).arguments(from: Choice(until: now), now: now) == ["--for", "forever"]
        && Choice().arguments(from: Choice(unlimited: true)) == ["--for", "off"])
var most = everything
most.until = nil
check(
    "every option",
    most.arguments(from: Choice()).joined(separator: " ")
        == "--for forever --on-power on --awake-closed off --lock-on-open on --display off --power-wait 45"
        + " --heat-stop 42 --floor 35 --closed-hours 0")
check(
    "switched off again",
    Choice().arguments(from: Choice(onPower: true, awakeClosed: false, heat: 45))
        == ["--on-power", "off", "--awake-closed", "on", "--heat-stop", "50"])
check(
    "one menu for the lid",
    LidAction.allCases.allSatisfy {
        var c = Choice()
        c.lid = $0
        return c.lid == $0 && c.awakeClosed == ($0 != .sleep)
    })

let cut = status { ($0.power, $0.lidClosed, $0.graceSeconds, $0.choice.powerWait) = ("battery", true, 200, 300) }
func waiting(_ seconds: Int) -> DaemonStatus {
    var c = cut.choice
    c.powerWait = seconds
    return cut.after(c)
}
check("a longer wait goes on", waiting(600).graceSeconds == 500 && waiting(600).keepsAwake)
check("one that is over already puts a closed Mac to sleep", waiting(60).graceSeconds == nil && !waiting(60).keepsAwake)
check("turning it off ends the wait", !cut.after(cut.choice, now: ["--for", "off"]).keepsAwake)

func stopped(_ celsius: Int, _ pressure: Int, on power: String) -> DaemonStatus {
    status {
        ($0.phase, $0.sleepDisabled, $0.owned, $0.lidClosed) = ("thermal", false, false, true)
        ($0.celsius, $0.thermalPressure, $0.power, $0.choice.unlimited) = (celsius, pressure, power, true)
    }
}
func reason(_ s: DaemonStatus) -> [String?] { [s.pause?.cause, s.pause?.resume] }
check(
    "stopped by macOS just below the limit",
    reason(stopped(48, 3, on: "AC")) == ["Battery at 48°C", "Resumes below 47°C"])
check(
    "a warning only once macOS itself warns",
    ["AC", "battery"].allSatisfy {
        reason(stopped(38, 3, on: $0)) == ["macOS heat warning", "Resumes when the warning ends"]
    })
check(
    "on battery it stops one level sooner, and says at which",
    reason(stopped(38, 2, on: "battery")) == ["macOS heat level 2", "Resumes at level 1"])
check(
    "without a number it promises none",
    [stopped(38, 1, on: "battery"), stopped(38, 2, on: "AC")].allSatisfy {
        reason($0) == [nil, "Resumes when it cools down"]
    })

func told(_ options: Options, _ states: DaemonStatus..., after: Double = 0) -> [Notice.Kind] {
    told(options, after: after, states)
}
func told(_ options: Options, after: Double, _ states: [DaemonStatus]) -> [Notice.Kind] {
    var notices = Notices()
    return states.enumerated().flatMap { i, s in
        notices.next(s, options, now: now.addingTimeInterval(Double(i) * after)).map(\.kind)
    }
}
let every = Options(alerts: Alerts(paused: true, ending: 5, heat: 5))
let dark = status {
    ($0.phase, $0.sleepDisabled, $0.owned) = ("released", false, false)
    ($0.displayHeld, $0.displayRequested, $0.choice.onPower) = (false, false, false)
}
let hot = status {
    ($0.phase, $0.sleepDisabled, $0.owned) = ("thermal", false, false)
    ($0.displayHeld, $0.displayRequested) = (false, false)
}
check("nothing chosen, nothing said", told(Options(), ready, dark, ready, hot).isEmpty)
check("the first report is not news", told(every, hot).isEmpty)
check("turning it on or off is no news", told(every, ready, dark, dark, ready).isEmpty)
check("a pause", told(every, ready, dark, ready, hot, hot) == [.paused])
func warm(_ celsius: Int?, on power: String = "AC") -> DaemonStatus {
    status { ($0.lidClosed, $0.celsius, $0.power) = (true, celsius, power) }
}
check("5° before the stop, once", told(every, warm(44), warm(45), warm(46), warm(43), warm(45)) == [.heat])
check(
    "a missing reading or a short stop is no reason to say it again",
    told(every, warm(44), warm(46), warm(nil), warm(46), status { $0.lidClosed = nil }, warm(46)) == [.heat])
check("again after it cooled down", told(every, warm(44), warm(45), warm(41), warm(45)) == [.heat, .heat])
check("not with the lid open or unread", told(every, ready, status { $0.celsius = 49 }, warm(nil)).isEmpty)
check("nor if nothing is wanted", told(Options(), warm(30), warm(49)).isEmpty)
let onBattery = Choice(unlimited: true)
check(
    "sooner on battery",
    [(39, []), (40, [.heat])].allSatisfy { (celsius: Int, want: [Notice.Kind]) in
        var s = warm(celsius, on: "battery")
        s.choice = onBattery
        return s.heatLimit == 45 && told(every, warm(30), s) == want
    })
func closed(_ minutes: Int, _ change: (inout DaemonStatus) -> Void = { _ in }) -> DaemonStatus {
    status {
        ($0.lidClosed, $0.power, $0.choice, $0.closedMinutes) = (true, "battery", onBattery, minutes)
        change(&$0)
    }
}
check(
    "five minutes before the limit for a closed lid, once",
    told(every, closed(234), closed(235), closed(236), closed(239)) == [.limit])
check(
    "again after the lid was open",
    told(every, closed(234), closed(235), ready, closed(0), closed(235)) == [.limit, .limit])
check(
    "a missing reading, a short connection or a nearby end is no reason to say it again",
    told(
        every, closed(234), closed(235), closed(235) { $0.lidClosed = nil }, closed(235),
        closed(236) { $0.power = "AC" }, closed(236)) == [.limit])
func both(_ timer: Double, _ minutes: ClosedRange<Int>) -> [Notice.Kind] {
    let choice = Choice(until: now.addingTimeInterval(timer))
    return told(every, after: 30, minutes.flatMap { m in [0, 1].map { _ in closed(m) { $0.choice = choice } } })
}
check("a limit and an end within the same minute are one notice", both(690, 229...239) == [.limit])
check("nothing about the end if the limit comes first", both(840, 229...239) == [.limit])
check("nor about the limit if the end comes first", both(570, 229...239) == [.ending])
check(
    "but about the limit once a longer time is chosen",
    told(
        every, after: 20,
        [(230, 320.0), (231, 320), (232, 320), (236, 3_600)].map { minutes, end in
            closed(minutes) { $0.choice = Choice(until: now.addingTimeInterval(end)) }
        }) == [.ending, .limit])
check(
    "not on power, without a limit, or when the chosen time ends first",
    [
        closed(235) { $0.power = "AC" }, closed(235) { $0.choice.closedHours = 0 },
        closed(235) { $0.choice = Choice(until: now.addingTimeInterval(100)) },
    ].allSatisfy { !told(every, closed(234), $0).contains(.limit) })
let ending = status { ($0.choice.until, $0.choice.onPower) = (now.addingTimeInterval(320), false) }
check("five minutes before the end", told(every, ending, ending, ending, ending, after: 10) == [.ending])
let paused = status {
    ($0.choice, $0.phase, $0.sleepDisabled, $0.displayRequested) = (ending.choice, "battery-low", false, false)
    $0.displayHeld = false
}
let powered = status { $0.choice.until = now.addingTimeInterval(320) }
check("nothing ends if power keeps it on", told(every, powered, powered, powered, powered, after: 10).isEmpty)
let cutLate = status { ($0.choice.until, $0.power) = (powered.choice.until, "battery") }
check("until it is unplugged", told(every, powered, powered, powered, cutLate, cutLate, after: 10) == [.ending])
let short = status { ($0.choice.until, $0.choice.onPower) = (now.addingTimeInterval(240), false) }
check("nor when it is close at the first report", told(every, short, short, after: 1).isEmpty)
check("not for five minutes just chosen", told(every, dark, short, short, after: 1).isEmpty)
func warnings(_ reports: (at: Double, before: Int)...) -> [String] {
    var notices = Notices()
    let s = status { ($0.choice.until, $0.choice.onPower) = (now.addingTimeInterval(900), false) }
    return reports.flatMap { report in
        notices.next(s, Options(alerts: Alerts(ending: report.before)), now: now.addingTimeInterval(report.at))
    }.map(\.title)
}
check("the time that is really left", warnings((0, 1), (720, 1), (725, 10)) == ["Turns off in 3 min"])
check(
    "a later warning chosen after the first",
    warnings((0, 10), (301, 10), (400, 1), (841, 1)) == ["Turns off in 10 min", "Turns off in 1 min"])
check(
    "a paused time has no end to announce, until it goes on",
    told(every, paused, paused, paused, after: 10).isEmpty
        && told(every, paused, paused, ending, after: 10) == [.ending])
check("a silent service is not a change", told(every, ready, status { $0.fresh = false }, ready).isEmpty)
let endless = status { $0.choice.unlimited = true }
check(
    "what follows a timer",
    Ending.allCases.map(dark.next) == Ending.allCases && ready.next(.sleep) == nil
        && status { ($0.lidClosed, $0.choice.onPower) = (true, false) }.next(.nothing) == .sleep)

let timing = status { ($0.choice.until, $0.choice.onPower) = (now.addingTimeInterval(60), false) }
func ranOut(_ reports: (Double, DaemonStatus)...) -> Int {
    var up = TimeUp()
    return reports.filter { up.happened($0.1, now: now.addingTimeInterval($0.0)) }.count
}
check("the time is up, once", ranOut((0, timing), (61, dark), (62, dark)) == 1)
check("the release is reported later", ranOut((0, timing), (60, status { $0.choice.onPower = false }), (62, dark)) == 1)
check("turned off early", ranOut((0, timing), (10, dark), (61, dark)) == 0)
let byHand = status { ($0.choice.onPower, $0.phase, $0.sleepDisabled, $0.offAt) = (false, "released", false, 7) }
check("turned off in the last seconds", ranOut((0, timing), (55, byHand), (61, byHand)) == 0)
check("power goes on", ranOut((0, timing), (61, ready), (70, dark)) == 0)
check("without an end instead", ranOut((0, timing), (30, endless), (61, endless), (65, dark)) == 0)
check("the Mac slept through it", ranOut((0, timing), (4000, dark)) == 0)
check(
    "paused before the end",
    ranOut((0, timing), (30, status { ($0.choice, $0.phase) = (timing.choice, "thermal") }), (61, dark)) == 0)
var shut = dark
shut.lidClosed = true
check("a closed Mac is left to the service", ranOut((0, timing), (61, shut)) == 0)
func follows(_ timed: DaemonStatus, _ ending: Ending) -> Ending? {
    var over = timed.choice.onPower && timed.power == "AC" ? ready : dark
    (over.lidClosed, over.clamshellSleeps, over.power) = (timed.lidClosed, timed.clamshellSleeps, timed.power)
    over.choice.onPower = timed.choice.onPower
    if over.holding { return nil }
    let byApp = ranOut((0, timed), (61, over)) == 1
    return over.sleepsAtOnce ? .sleep : byApp ? ending : .nothing
}
let untrue = [false, true].flatMap { closed in
    [true, false].flatMap { clamshell in
        ["AC", "battery"].flatMap { power in
            [false, true].flatMap { auto in
                Ending.allCases.filter { ending in
                    let s = status {
                        ($0.choice.until, $0.choice.onPower, $0.power) = (timing.choice.until, auto, power)
                        ($0.lidClosed, $0.clamshellSleeps) = (closed, clamshell)
                    }
                    return s.next(ending) != follows(s, ending)
                }.map { "\(closed) \(clamshell) \(power) \(auto) \($0)" }
            }
        }
    }
}
check("what the panel says about the end comes true \(untrue)", untrue.isEmpty)
let shared = status {
    ($0.choice.until, $0.choice.onPower, $0.owned, $0.lidClosed) = (timing.choice.until, false, false, true)
}
check(
    "no sleep is promised while another app holds",
    !shared.sleepsAtOnce && Ending.allCases.allSatisfy { shared.next($0) == .nothing })
check("nothing on a lid nobody can read", ranOut((0, timing), (61, status { ($0, $0.lidClosed) = (dark, nil) })) == 0)
var foreignly = dark
foreignly.sleepDisabled = true
check("another app keeps it on", ranOut((0, timing), (61, foreignly), (200, foreignly)) == 0)

func heard(_ reports: DaemonStatus...) -> [Cue] {
    var cues = Cues()
    return reports.compactMap { cues.next($0) }
}
var lidDown = ready
lidDown.lidClosed = true
check(
    "a sound for on, closing the lid while on, and off",
    heard(dark, ready, lidDown, ready, dark) == [.on, .closed, .off])
check("a pause has its own, and going on again sounds like on", heard(ready, hot, ready) == [.paused, .on])
let unread = status { $0.sleepDisabled = nil }
check("a pause sounds before the Mac can sleep, and once", heard(ready, pausing, hot) == [.paused])
check("off sounds while another app keeps it on", heard(ready, foreign) == [.off])
check("no sound for a reading that failed", heard(ready, unread, ready).isEmpty)
check(
    "on sounds once macOS stops refusing, not when the service sets it again",
    heard(dark, refused, ready) == [.on] && heard(ready, pending, ready).isEmpty)
let blind = status { ($0.phase, $0.sleepDisabled) = ("thermal", nil) }
check("a pause sounds even if the setting can't be read", heard(ready, blind, hot) == [.paused])
check(
    "nothing at the first report, for no change, or for a lid closed while off",
    heard(ready, ready, status { $0.fresh = false }, ready).isEmpty && heard(dark, shut).isEmpty)

let suite = FileManager.default.temporaryDirectory.appending(path: "LidwardPreferencesTests.\(UUID().uuidString)").path
let store = UserDefaults(suiteName: suite)!
func preferences(_ old: [String: Any] = [:]) -> Preferences {
    store.removePersistentDomain(forName: suite)
    for (key, value) in old { store.set(value, forKey: key) }
    return Preferences(store)
}
check("a new user starts with nothing on", preferences().options == Options())
let kept = preferences()
let changed = Options(
    updates: .install, countdown: true, sounds: true, alerts: Alerts(paused: true, ending: 1, heat: 10), ending: .sleep,
    idleMinutes: 10, idleFloor: 0, wifiMinutes: 10)
kept.options = changed
kept.removeLeftovers()
check("every setting is remembered", kept.options == changed && Preferences(store).options == changed)
kept.options = Options()
check("and so is going back", Preferences(store).options == Options())
kept.lastTime = 120
check("the last time too", kept.lastTime == 120)
check(
    "a time that only earlier versions had doesn't become no limit",
    [15, 240, 480, 720].allSatisfy { preferences(["timerMinutes": $0]).lastTime == $0 })
let unreadable = preferences([
    "updates": "always", "ending": "restart", "idleDimMinutes": 7,
    "alertEnding": 7, "reconnectMinutes": 2,
    "idleDimFloor": 90, "timerMinutes": 7,
])
check("damaged settings read as the defaults", unreadable.options == Options() && unreadable.lastTime == 0)
store.removePersistentDomain(forName: suite)

let answers: [(String, ScreenLock.Answer)] = [
    ("2026-01-02 03:04:05.678 sysadminctl[1:2] screenLock delay is immediate", .atOnce),
    ("sysadminctl[1:2] screenLock delay is 300 seconds", .later), ("sysadminctl[1:2] screenLock is off", .later),
    ("Usage: sysadminctl", .unknown), ("", .unknown), ("screenLock is immediate?", .unknown),
]
check("only “immediately” locks at once", answers.allSatisfy { ScreenLock.read($0.0) == $0.1 })

let logFolder = FileManager.default.temporaryDirectory.appending(path: "LidwardLogTests.\(UUID().uuidString)")
func logged(_ name: String = "app.jsonl") -> [[String: Any]] {
    let text = (try? String(contentsOf: logFolder.appending(path: name), encoding: .utf8)) ?? ""
    return text.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}
AppLog.note("test", "nobody opened the log")
check("without a folder nothing is written", !FileManager.default.fileExists(atPath: logFolder.path))
AppLog.folder = logFolder
AppLog.note("choice", "--for 1h", .info, ["ok": true])
AppLog.note("update", "stopped: \(NSHomeDirectory())/Downloads", .error)
AppLog.note("update", "stopped: \(NSHomeDirectory())/Downloads", .error)
check(
    "each line says when, what and how bad",
    logged().count == 2 && logged()[0]["event"] as? String == "choice" && logged()[0]["ok"] as? Bool == true
        && logged()[1]["level"] as? String == "ERROR" && logged().allSatisfy { $0["by"] as? String == "app" })
check(
    "repeated trouble is noted once, without the user's folder",
    logged()[1]["message"] as? String == "stopped: ~/Downloads")
let ownLines = (try? String(contentsOf: logFolder.appending(path: "app.jsonl"), encoding: .utf8)) ?? ""
check("recent activity leaves the app's lines out", LogEvent.read(ownLines) == .init(events: [], complete: true))
AppLog.limit = 100
AppLog.note("options", "past the limit")
AppLog.note("options", "a new file")
AppLog.note("options", "and another")
check("two files at most", logged("app.1.jsonl").count == 1 && logged().isEmpty)
AppLog.folder = nil
try? FileManager.default.removeItem(at: logFolder)

let folder = FileManager.default.temporaryDirectory.appending(path: "LidwardPlaceTests.\(UUID().uuidString)")
let (here, there) = (folder.appending(path: "Lidward.app"), folder.appending(path: "Awake.app"))
try FileManager.default.createDirectory(at: here, withIntermediateDirectories: true)
let place = LidwardCLI.place(here.path)?.split(separator: "\n") ?? []
try FileManager.default.moveItem(at: here, to: there)
check(
    "the service learns the app's path and the number it keeps after a move",
    place.count == 2 && place[0] == here.path && UInt64(place[1]) != nil
        && LidwardCLI.place(there.path) == "\(there.path)\n\(place[1])")
check("a running app that moved leaves its number in place", LidwardCLI.place(here.path) == nil)

let noted = folder.appending(path: "lidward.jsonl")
try? Data("one".utf8).write(to: noted)
var (loads, readable) = (0, true)
let recentLog = RecentLog(files: [noted, folder.appending(path: "missing")]) {
    loads += 1
    return LidwardCLI.Result(ok: readable, output: "")
}
let opened = ContinuousClock.now
for passed in [0, 10, 50] { _ = recentLog.read(now: opened + .seconds(passed)) }
check("an unchanged log is read once a minute", loads == 1)
_ = recentLog.read(now: opened + .seconds(60))
check("the times keep moving in an unchanged log", loads == 2)
try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: noted.path)
readable = false
_ = recentLog.read(now: opened + .seconds(61))
check("a changed log is read at once", loads == 3)
check("a failed read is tried again", !recentLog.read(now: opened + .seconds(62)).complete && loads == 4)
try? FileManager.default.removeItem(at: folder)

let garbled = LidwardCLI.exec("/usr/bin/printf", ["\\377"])
check("malformed command output is not an empty success", !garbled.ok)
let output = LidwardCLI.exec("/usr/bin/printf", ["%090000d", "1"], timeout: 5)
check("read large CLI output before waiting", output.ok && output.output.count == 90000)
let began = Date()
let timeout = LidwardCLI.exec("/bin/sh", ["-c", "trap '' TERM; /bin/sleep 3; exit 0"], timeout: 0.25)
check("time out even when TERM is ignored", !timeout.ok && Date().timeIntervalSince(began) < 2)
let inherited = LidwardCLI.exec("/bin/sh", ["-c", "/bin/sleep 3 & exit 0"], timeout: 0.25)
check("a grandchild holding the pipe cannot block the queue", !inherited.ok && Date().timeIntervalSince(began) < 2)
check("next command still runs", LidwardCLI.exec("/usr/bin/true", []).ok)
exit(failed == 0 ? 0 : 1)
