import Foundation

Language.korean = true
var failed = 0
func check(_ name: String, _ ok: Bool) {
    if !ok { failed += 1 }
    print("\(ok ? "PASS" : "FAIL")  \(name)")
}

let ready = DaemonStatus(
    fresh: true, installed: true, phase: "holding", sleepDisabled: true, owned: true, power: "AC", battery: 80,
    lidClosed: false, displayHeld: true, displayRequested: true, version: DaemonStatus.minimumServiceVersion,
    thermalPressure: 0, reason: "ac", choice: Choice(onPower: true))

func status(_ change: (inout DaemonStatus) -> Void) -> DaemonStatus {
    var copy = ready
    change(&copy)
    return copy
}

check("confirmed hold", ready.holding && ready.title == "절전 방지 켜짐" && ready.updateWaitReason == nil)
check("service absent", DaemonStatus().serviceAction == "설치" && !DaemonStatus().holding)
check("a silent service hides the old state", status { $0.fresh = false }.title == "다시 설치 필요")
for old in ["0.4.6", "0.5.5", "0.6.9", "0.8.0"] {
    check("\(old) doesn’t know these options", status { $0.version = old }.needsServiceUpdate)
}
check("do not downgrade a newer service", !status { $0.version = "9.0.0" }.needsServiceUpdate)
check("ambiguous versions cannot force a reinstall", !status { $0.version = "0.5-beta" }.needsServiceUpdate)
let current = DaemonStatus.minimumServiceVersion
for version in [nil, "", "broken", "1.2", "0.01.2", "0.5.1\n"] {
    let invalid = status { $0.version = version }
    check(
        "unreadable service version has a warning without a privileged action: \(String(describing: version))",
        invalid.serviceVersionUnknown && invalid.title == "상태를 알 수 없음" && !invalid.canChoose
            && invalid.serviceAction == nil && invalid.updateWaitReason != nil)
}
for invalid in ["", "1.1", "-1.0.0", "+1.0.0", "v0.4.0", "01.0.0", "0..4.6", "1.1.1.dev"] {
    check("strict release version \(invalid)", LidwardVersion.isOlder(invalid, than: "2.0.0") == nil)
}
let pending = status {
    $0.sleepDisabled = false
    $0.pendingSleepDisabled = true
}
check("a request alone is not a confirmed hold", !pending.holding && pending.issue == "켜는 중")
let effective = status { $0.owned = false }
check(
    "effective external hold keeps display management without claiming ownership",
    effective.holding && effective.externalHold && effective.title == ready.title
        && effective.updateWaitReason == nil)
let foreign = status {
    $0.owned = false
    $0.phase = "off"
}
check(
    "external hold after release explains the conflict",
    !foreign.holding && foreign.summary.contains("다른 앱") && foreign.updateWaitReason?.contains("다른 앱") == true)
let unknownOwner = status { $0.owned = nil }
check(
    "missing ownership is not a confirmed external hold",
    !unknownOwner.externalHold && unknownOwner.title == "상태를 알 수 없음")
let overheated = status {
    $0.phase = "thermal"
    $0.power = "unknown"
    $0.sleepDisabled = false
    $0.displayRequested = false
    $0.displayHeld = false
}
check("heat has priority even with missing power", overheated.title == "과열로 중지됨" && overheated.issue == nil)
let pausing = status {
    $0.phase = "battery-low"
    $0.choice.unlimited = true
    $0.power = "battery"
    $0.pendingSleepDisabled = false
}
check(
    "the reason for a pause is known before the release is confirmed",
    pausing.title == "끄는 중" && pausing.pause?.title == "배터리 부족으로 중지됨" && pausing.pause?.note == "전원을 연결하면 다시 켜짐")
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
check("unconfirmed release", releasing.title == "끄는 중")
let failedDisplay = status { $0.displayHeld = false }
check("separate display failure", failedDisplay.holding && failedDisplay.title == "화면이 꺼질 수 있음")
let noPower = status { $0.power = "?" }
check("unknown power is not battery", noPower.title == "상태를 알 수 없음")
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
var legacy = status {
    $0.version = "0.6.0"
    $0.settingsError = "bad settings"
    $0.phase = "released"
    $0.owned = false
    $0.sleepDisabled = false
    $0.displayRequested = false
    $0.displayHeld = false
}
check(
    "repair a legacy configuration without hiding its error",
    legacy.serviceWaitReason == nil && legacy.updateWaitReason != nil && legacy.issue != nil)
for change in [
    { $0.lidClosed = true }, { $0.lidClosed = nil }, { $0.power = "battery" },
    { $0.discharging = true }, { $0.pendingSleepDisabled = false },
    { $0.version = DaemonStatus.minimumServiceVersion }, { $0.version = nil }, { $0.displayRequested = true },
] as [(inout DaemonStatus) -> Void] {
    var s = legacy
    change(&s)
    check("other conditions still prevent repair", s.serviceWaitReason != nil)
}
check(
    "battery advice does not require opening the lid",
    status {
        $0.lidClosed = true
        $0.power = "battery"
    }.updateWaitReason == "전원을 연결하세요")
let blocked = [
    DaemonStatus(), status { $0.fresh = false }, noPower, status { $0.lidClosed = nil },
    status {
        $0.lidClosed = true
        $0.owned = false
    },
    status {
        $0.lidClosed = true
        $0.phase = "grace"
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
    let time = String(format: "%02d", second)
    return #"{"timestamp":"2026-12-01T01:00:\#(time).100Z","event":"\#(event)","message":"\#(message)"}"#
}
let many = (0..<50).map { line($0 % 2 == 0 ? "holding" : "released", $0) }.joined(separator: "\n")
let logs = LogEvent.read(many)
check(
    "only the latest changes, newest first",
    logs.complete && logs.events.count == LogEvent.limit && logs.events.first?.title == "꺼짐")
check("no raw output on screen", logs.events.allSatisfy { !$0.title.contains("private") })
let repeated = ["holding", "start", "holding", "power", "holding"].enumerated().map { line($1, $0) }
check(
    "a restarted service is not a new change",
    LogEvent.read(repeated.joined(separator: "\n")).events.map(\.title) == ["켜짐"])
let pauses = LogEvent.read(
    [
        line("holding", 1), line("battery_low", 2), line("released", 3),
        line("battery_low", 20, message: "battery is safe again"), line("holding", 21), line("released", 40),
        line("battery_low", 50), line("battery_low", 55, message: "battery is safe again"),
    ].joined(separator: "\n"))
check(
    "a pause explains why it turned off, and only then",
    pauses.events.map(\.title) == ["꺼짐", "켜짐", "배터리 부족으로 중지됨", "켜짐"])
let folded = LogEvent.read([line("sleep", 7), line("sleep", 6), line("system_sleep", 8)].joined(separator: "\n"))
check("going to sleep differs from waking", folded.events.map(\.title) == ["깨어남", "절전"])
let tie = LogEvent.read([line("released", 2), line("holding", 2)].joined(separator: "\n"))
check("keep original sequence for equal timestamps", tie.events.map(\.title) == ["켜짐", "꺼짐"])
func started(_ version: String, _ second: Int) -> String {
    line("start", second).replacingOccurrences(of: #""event""#, with: #""version":"\#(version)","event""#)
}
let versions = [started("0.6.0", 1), started("0.6.0", 2), started("0.7.0", 3), started("private", 4)]
check(
    "only a new version of the service is worth a line",
    LogEvent.read(versions.joined(separator: "\n")).events.map(\.title) == ["0.7.0 버전으로 업데이트"])
check(
    "empty logs are distinct from failure", LogEvent.read("").complete && !LogEvent.read("", commandOK: false).complete)
let partial = LogEvent.read(line("holding", 1) + "\nmalformed")
check("partial output is visible and marked", !partial.complete && partial.events.count == 1)
check(
    "routine samples are hidden",
    ["phase", "inputs", "snapshot", "power", "conditions", "task", "stop"].allSatisfy {
        LogEvent.read(line($0, 0)).events.isEmpty
    })

let oldNetworkEvents = LogEvent.read(
    [line("wifi", 1, message: "power cycle starting"), line("network", 2, message: "network is back")].joined(
        separator: "\n"))
check("ignore retired network events", oldNetworkEvents.complete && oldNetworkEvents.events.isEmpty)

check("FileVault unavailable", FileVault.read { _ in "permission denied" } == .unavailable)
check("cannot confirm authenticated restart", FileVault.read { $0 == "isactive" ? "true" : "" } == .unavailable)
check("FileVault off", FileVault.read { _ in "false" } == .off)
check("FileVault supported", FileVault.read { _ in "true" } == .supported)
check("FileVault unsupported", FileVault.read { $0 == "isactive" ? "true" : "false" } == .unsupported)

let settingsFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
if mkfifo(settingsFile.path, 0o600) != 0 { fatalError("fixture") }
check("never block the menu on a pipe", !DaemonStatus.load(path: settingsFile.path, cliPath: settingsFile.path).fresh)
try FileManager.default.removeItem(at: settingsFile)
try Data(repeating: 65, count: 128 * 1024 + 1).write(to: settingsFile)
check("reject oversized data", !DaemonStatus.load(path: settingsFile.path, cliPath: settingsFile.path).fresh)
try FileManager.default.removeItem(at: settingsFile)
var report: [String: Any] = [
    "pid": Int(getpid()), "dry_run": false, "updated_at": Date().timeIntervalSince1970,
    "discharging": false, "power": "AC", "phase": "holding", "display_held": true, "lid_closed": false,
    "sleep_disabled": true, "owned": true, "battery_percent": 800, "version": current,
]
func loadReport() throws -> DaemonStatus {
    try JSONSerialization.data(withJSONObject: report).write(to: settingsFile, options: .atomic)
    return DaemonStatus.load(path: settingsFile.path, cliPath: settingsFile.path)
}
check("valid live report", try (loadReport().updateWaitReason == nil))
report["owned"] = false
check("load external owner", try loadReport().externalHold)
report.removeValue(forKey: "owned")
check("missing owner cannot claim a hold", try loadReport().owned == nil)
report["owned"] = 1
check("numeric values cannot claim ownership", try loadReport().owned == nil)
report["owned"] = true
report["version"] = "0.5-invalid"
check("a malformed version is unknown", try loadReport().serviceVersionUnknown)
report["version"] = current
report["clamshell_sleeps"] = false
report["reason"] = "timer"
report["heat_notice"] = true
report["grace_remaining_s"] = 12
report["power_muted"] = true
report["closed_min"] = 30
var saved: [String: Any] = [
    "until": 1_800_000_000, "off_at": 7, "unlimited": true, "on_power": true, "others": true,
    "met_until": 4_000_000_000, "linger_s": 300, "display": false, "lock_on_open": true, "lock_after_s": 60,
    "heat_warm": "notify", "heat_hot": "stop", "heat_early": false, "heat_after_s": 15, "battery_floor": 35,
    "closed_hours": 0,
]
report["conditions"] = saved
report["readings"] = ["charging": true, "minutes": NSNull(), "celsius": 31, "watts": 19, "charger_watts": 94]
let chosen = try loadReport()
check(
    "read the measurements",
    chosen.charging == true && chosen.minutes == nil && chosen.celsius == 31 && chosen.watts == 19
        && chosen.chargerWatts == 94)
let everything = Choice(
    until: Date(timeIntervalSince1970: 1_800_000_000), unlimited: true, onPower: true, others: true, linger: 300,
    display: false, lockOnOpen: true, lockAfter: 60, heatWarm: .notify, heatHot: .stop,
    heatEarly: false, heatAfter: 15, floor: 35, closedHours: 0)
check("read every option", chosen.choice == everything && chosen.met)
check(
    "read the state behind it",
    chosen.reason == "timer" && chosen.heatNotice && chosen.graceSeconds == 12 && chosen.powerMuted
        && chosen.offAt == 7 && chosen.closedMinutes == 30
        && chosen.clamshellSleeps == false)
report["readings"] = "?"
report["grace_remaining_s"] = NSNull()
check("measurements may be missing", try loadReport().celsius == nil && loadReport().graceSeconds == nil)
saved = [
    "until": NSNull(), "met_until": 1, "linger_s": 9999, "lock_after_s": -1, "heat_warm": "saver", "heat_hot": 3,
    "heat_after_s": 0, "battery_floor": 5, "closed_hours": 13, "others": "yes", "on_power": NSNull(),
]
report["conditions"] = saved
check("unknown values read as the defaults", try loadReport().choice == Choice() && !loadReport().met)
report.removeValue(forKey: "conditions")
check("an older service has no options", try loadReport().choice == Choice())
check("invalid battery percentage is hidden", try loadReport().battery == nil)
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
report["pid"] = Int.max
check("invalid pid cannot authorize replacement", try !(loadReport().updateWaitReason == nil))
report["pid"] = Int(getpid())
report.removeValue(forKey: "discharging")
check("unknown discharge state cannot authorize an update", try !(loadReport().updateWaitReason == nil))
try FileManager.default.removeItem(at: settingsFile)

// Triggers and by hand, by supply.
/// Plugged in or not, the app’s triggers met or not.
func wanted(_ choice: Choice, muted: Bool = false) -> [Bool] {
    [("AC", true), ("AC", false), ("battery", true), ("battery", false)].map { power, met in
        status { ($0.choice, $0.power, $0.met, $0.powerMuted) = (choice, power, met, muted) }.wanted
    }
}
check("no trigger", wanted(Choice()) == [false, false, false, false])
check("power", wanted(Choice(onPower: true)) == [true, true, false, false])
check("one of the app’s", wanted(Choice(others: true)) == [true, false, true, false])
check("any of them", wanted(Choice(onPower: true, others: true)) == [true, true, true, false])
check("power waits after off", wanted(Choice(onPower: true, others: true), muted: true) == [true, false, true, false])
check(
    "by hand it needs no trigger, and none can end it",
    [Choice(until: Date(timeIntervalSinceNow: 60)), Choice(unlimited: true)].allSatisfy {
        $0.manual && wanted($0) == [true, true, true, true] && wanted($0, muted: true) == [true, true, true, true]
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
func minutesLeft(_ seconds: Double) -> Int? {
    status { $0.choice.until = now.addingTimeInterval(seconds) }.minutesLeft(at: now)
}
check(
    "a started minute still counts",
    minutesLeft(1) == 1 && minutesLeft(60) == 1 && minutesLeft(61) == 2 && minutesLeft(0) == nil
        && minutesLeft(-5) == nil
)
check(
    "durations read naturally",
    [1, 60, 61, 240].map(DaemonStatus.duration) == ["1분", "1시간", "1시간 1분", "4시간"])
check(
    "closing the lid matters only without an external display",
    closed.sleepsAtOnce && !ready.sleepsAtOnce
        && !status {
            $0.lidClosed = true
            $0.clamshellSleeps = false
        }.sleepsAtOnce)

let measured = status {
    ($0.battery, $0.thermalPressure, $0.lidClosed) = (80, 0, true)
    ($0.charging, $0.celsius, $0.watts, $0.chargerWatts) = (false, 31, 19, 94)
}
var unplugged = measured
(unplugged.power, unplugged.discharging, unplugged.minutes) = ("battery", true, 200)
(unplugged.battery, unplugged.thermalPressure, unplugged.celsius) = (19, 3, nil)
check(
    "measurements read naturally",
    measured.vitals.map(\.short) == ["80%", "31° 정상", "닫힘"]
        && measured.vitals.map(\.full) == ["80% · 전원 연결됨", "정상 · 배터리 31°C", "닫힘"]
        && measured.usage?.full == "19W · 충전기 94W" && !measured.vitals.contains(where: \.alert))
check(
    "a limit that is reached stands out",
    unplugged.vitals.map(\.full) == ["19% · 3시간 20분 남음", "과열", "닫힘"] && unplugged.usage?.full == "19W"
        && unplugged.vitals.map(\.alert) == [true, true, false])
unplugged.power = "unknown"
check("an unknown supply is not called plugged in", unplugged.vitals.first?.full == "19%")
check("a silent service has no measurements", status { $0.fresh = false }.vitals.isEmpty)

// A choice shows at once and gives way to the service's report.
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
next.until = now
var close = next
close.until = now.addingTimeInterval(9)
check("the service may round the end of a timer", next.matches(close))
close.until = now.addingTimeInterval(60)
check("another timer is another choice", !next.matches(close))

// Only what changed goes to the service.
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
        == "--for forever --on-power on --others on --linger 300s --display off"
        + " --lock-on-open on --lock-after 60s --heat-warm notify --heat-hot stop --heat-early off --heat-after 15"
        + " --floor 35 --closed-hours 0")
check(
    "switched off again",
    Choice().arguments(from: Choice(onPower: true, linger: 60, lockAfter: 60, heatHot: .stop))
        == ["--on-power", "off", "--linger", "off", "--lock-after", "off", "--heat-hot", "none"])

// What only the app can see.
func meets(_ trigger: Trigger, _ change: (inout Surroundings) -> Void = { _ in }) -> Bool {
    var s = Surroundings(running: ["a", "b"], inFront: "b", weekday: 2, minute: 600)
    change(&s)
    var t = trigger
    t.on = false
    let off = s.meet(t)
    t.on = true
    return s.meet(t) && !off
}
check("without a condition it is never met", !meets(Trigger()) && !Trigger(on: true).active)
check("presets are off", Trigger.presets.allSatisfy { !$0.on && !$0.conditions.isEmpty } && !Options().watches)
check("one that is on needs the app", Options(triggers: [Trigger(on: true, display: true)]).watches)
check("an app is open", meets(Trigger(apps: ["a", "z"])) && !meets(Trigger(apps: ["z"])))
check("an app is in front", meets(Trigger(apps: ["b"], inFront: true)) && !meets(Trigger(apps: ["a"], inFront: true)))
check("a display", !meets(Trigger(display: true)) && meets(Trigger(display: true)) { $0.externalDisplay = true })
check("power", !meets(Trigger(power: true)) && meets(Trigger(power: true)) { $0.plugged = true })
func at(_ hours: Trigger.Hours, _ times: [(Int, Int)]) -> [Bool] {
    times.map { day, minute in meets(Trigger(hours: hours)) { ($0.weekday, $0.minute) = (day, minute) } }
}
check(
    "working hours",
    at(.init(), [(2, 539), (2, 540), (6, 1079), (6, 1080), (7, 600), (1, 600)])
        == [false, true, true, false, false, false])
check(
    "past midnight belongs to the day before",
    at(
        .init(days: [6, 7], from: 22 * 60, to: 6 * 60),
        [(6, 1319), (6, 1320), (7, 0), (7, 359), (7, 360), (1, 100), (6, 100), (2, 100)])
        == [false, true, true, true, false, true, false, false])
check(
    "the same start and end is all day",
    at(.init(days: [2], from: 0, to: 0), [(2, 0), (2, 1439), (3, 0)]) == [
        true, true, false,
    ])
check("hours without a day are never met", at(.init(days: []), [(2, 600)]) == [false])
let work = Trigger(power: true, hours: .init())
check(
    "all of its conditions",
    !meets(work) && meets(work) { $0.plugged = true } && !meets(work) { ($0.plugged, $0.minute) = (true, 0) })
var renamed = Trigger(id: "a", name: "A", on: true, display: true)
renamed.name = "B"
check(
    "a new name is the same trigger, another condition isn’t",
    renamed.meets(as: Trigger(id: "a", name: "A", display: true)) && !renamed.meets(as: Trigger(id: "a", power: true)))

/// The seconds at which something is reported, when the service agrees after one.
func reports(_ met: (Int) -> Bool, accepted: Bool = true, failing: Range<Int> = 0..<0) -> [String] {
    var (lease, known) = (Lease(), false)
    return (0..<200).compactMap { t in
        let now = start.advanced(by: .seconds(t))
        guard let answer = lease.next(met: met(t), known: known, now: now) else { return nil }
        if failing.contains(t) {
            lease.failed(now: now)
        } else if accepted {
            known = answer == Lease.met
        }
        return "\(t):\(answer[1])"
    }
}
check("nothing to report", reports { _ in false }.isEmpty)
check("renew while it lasts", reports { _ in true } == ["0:120", "60:120", "120:120", "180:120"])
check("say at once when it ends", reports { $0 < 70 } == ["0:120", "60:120", "70:0"])
check(
    "a refusal isn’t repeated every second",
    reports({ _ in true }, accepted: false).prefix(3) == ["0:120", "10:120", "20:120"])
check(
    "a failed end is tried again",
    reports({ $0 < 5 }, failing: 5..<20) == ["0:120", "5:0", "15:0", "25:0"])
check(
    "a failed renewal is tried again before the answer runs out",
    reports({ _ in true }, failing: 60..<75) == ["0:120", "60:120", "70:120", "80:120", "140:120"])

// Notifications.
func told(_ options: Options, _ states: DaemonStatus..., after: Double = 0) -> [Notice.Kind] {
    var notices = Notices()
    return states.enumerated().flatMap { i, s in
        notices.next(s, options, now: now.addingTimeInterval(Double(i) * after)).map(\.kind)
    }
}
let every = Options(notifyPause: true, notifyEnd: true, notifyChange: true)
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
check("on and off", told(every, ready, dark, dark, ready) == [.state, .state])
check("a pause", told(Options(notifyPause: true), ready, dark, ready, hot, hot) == [.state])
let warmer = status { $0.heatNotice = true }
check("heat, once", told(Options(), ready, warmer, warmer) == [.heat])
let ending = status { $0.choice.until = now.addingTimeInterval(320) }
check("five minutes before the end", told(every, ending, ending, ending, ending, after: 10) == [.ending])
let short = status { $0.choice.until = now.addingTimeInterval(240) }
check("nor when it is close at the first report", told(every, short, short, after: 1).isEmpty)
check("not for five minutes just chosen", told(every, ready, short, short, after: 1).isEmpty)
check("a silent service is not a change", told(every, ready, status { $0.fresh = false }, ready).isEmpty)

// Saved settings.
let suite = "LidwardPreferencesTests.\(UUID().uuidString)"
let store = UserDefaults(suiteName: suite)!
func preferences(_ old: [String: Any] = [:], used: Bool = false) -> Preferences {
    store.removePersistentDomain(forName: suite)
    for (key, value) in old { store.set(value, forKey: key) }
    let p = Preferences(store)
    p.keepEarlierDefaults(used: used)
    return p
}
check("a new user starts with nothing on", preferences().options == Options())
let earlier = Options(updates: .install, countdown: true, notifyPause: true)
check("an earlier user keeps what was on", preferences(used: true).options == earlier)
check(
    "and what they had turned off",
    preferences(["automaticUpdates": false, "notifyEvents": false, "menuBarCountdown": false]).options
        == Options(updates: .never))
let kept = preferences(used: true)
var changed = Options(
    updates: .notify, countdown: false, notifyPause: false, notifyEnd: true, notifyChange: true, idleMinutes: 10,
    idleFloor: 0, wifi: true, wifiAfter: 5, wifiAgain: 30, wifiClosedOnly: false,
    triggers: [
        Trigger(id: "x", name: "X", on: true, power: true, display: true, apps: ["a"], inFront: true, hours: .init())
    ])
kept.options = changed
kept.keepEarlierDefaults(used: true)
check("every setting is remembered, and the upgrade runs once", kept.options == changed)
check(
    "and all triggers can be deleted",
    {
        kept.options.triggers = []
        return kept.options.triggers.isEmpty
    }())
(kept.lastTime, kept.muted) = (120, ["b", "a"])
check("the last time and the muted triggers too", kept.lastTime == 120 && kept.muted == ["a", "b"])
func damaged(_ triggers: [Trigger]) -> [Trigger] {
    preferences(["asksFirst": true, "triggers": (try? JSONEncoder().encode(triggers)) ?? Data()]).options.triggers
}
let odd = damaged([
    Trigger(id: "a", name: String(repeating: "x", count: 99), on: true, apps: (0..<20).map(String.init)),
    Trigger(id: "a", on: true, display: true),
    Trigger(id: "b", on: true, power: true, hours: .init(days: [0, 9], from: 1440, to: -1)),
])
check(
    "damaged triggers never keep it on by accident",
    odd.map(\.id) == ["a", "b"] && odd[0].name.count == Trigger.longestName && odd[0].apps.count == Trigger.mostApps
        && !odd[1].on && odd[1].hours == .init())
check("and there is an end to them", damaged((0..<99).map { Trigger(id: "\($0)") }).count == Trigger.most)
let unreadable = preferences([
    "asksFirst": true, "updates": "always", "triggers": Data("?".utf8), "idleDimMinutes": 7, "idleDimFloor": 90,
    "wifiAfter": 0, "timerMinutes": 7,
])
check("damaged settings read as the defaults", unreadable.options == Options() && unreadable.lastTime == 0)
store.removePersistentDomain(forName: suite)

// Turning it off with triggers met, here or elsewhere. Power stands in for
// anything that comes and goes.
let memory = preferences()
var watcher = TriggerWatcher(memory)
let plugs = [Trigger(id: "plug", on: true, power: true)]
var seen = status { ($0.choice.onPower, $0.choice.others) = (false, true) }
/// What is sent after so many seconds. The service agrees at once.
func answer(_ second: Double, _ change: (inout DaemonStatus) -> Void = { _ in }) -> String? {
    change(&seen)
    let sent = watcher.tick(plugs, seen, now: start.advanced(by: .seconds(second)))
    if let sent { seen.met = sent == Lease.met }
    return sent?[1]
}
check("a met trigger is reported", answer(0) == "120" && answer(1) == nil)
check(
    "off, wherever it came from, lasts while the trigger is met",
    answer(2) { ($0.offAt, $0.met) = (5, false) } == "0" && answer(3) == nil && answer(100) == nil
        && watcher.muted == ["plug"])
check(
    "a moment without it is not the end of it",
    answer(101) { $0.power = "battery" } == nil && answer(103) { $0.power = "AC" } == nil && watcher.muted == ["plug"])
watcher = TriggerWatcher(memory)
check("a new start of the app remembers", answer(110) == nil && watcher.muted == ["plug"])
_ = answer(120) { $0.power = "battery" }
_ = answer(126)
check("met anew, it counts, and the same off isn’t repeated", answer(127) { $0.power = "AC" } == "120")
check("another off is", answer(128) { ($0.offAt, $0.met) = (6, false) } == "0" && watcher.muted == ["plug"])
watcher.muted = []
check("choosing it again counts at once", answer(129) == "120")

// Someone else’s triggers keep it on: only their app may end that.
watcher = TriggerWatcher(preferences())
seen = status { ($0.choice.others, $0.met, $0.power) = (true, true, "battery") }
check("an app that never said so doesn’t end it", answer(0) == nil && answer(30) == nil)

// The app in front, while Lidward itself asks something.
watcher.front = { "com.apple.finder" }
let slides = [Trigger(id: "front", on: true, apps: ["com.apple.finder"], inFront: true)]
check("an app in front is met", watcher.met(slides, ready).count == 1)
watcher.front = { Bundle.main.bundleIdentifier }
check("a question from Lidward doesn’t end that", watcher.met(slides, ready).count == 1)
watcher.front = { "com.apple.dock" }
check("another app does", watcher.met(slides, ready).isEmpty)
store.removePersistentDomain(forName: suite)

let answers: [(String, ScreenLock.Answer)] = [
    ("2026-01-02 03:04:05.678 sysadminctl[1:2] screenLock delay is immediate", .atOnce),
    ("sysadminctl[1:2] screenLock delay is 300 seconds", .later), ("sysadminctl[1:2] screenLock is off", .later),
    ("Usage: sysadminctl", .unknown), ("", .unknown), ("screenLock is immediate?", .unknown),
]
check("only “immediately” locks at once", answers.allSatisfy { ScreenLock.read($0.0) == $0.1 })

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
