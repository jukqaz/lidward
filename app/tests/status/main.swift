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
    thermalPressure: 0)

func status(_ change: (inout DaemonStatus) -> Void) -> DaemonStatus {
    var copy = ready
    change(&copy)
    return copy
}

check("confirmed hold", ready.holding && ready.title == "절전 방지 켜짐" && ready.updateWaitReason == nil)
check("service absent", DaemonStatus().serviceAction == "설치" && !DaemonStatus().holding)
check("a silent service hides the old state", status { $0.fresh = false }.title == "다시 설치 필요")
for old in ["0.4.6", "0.5.5", "0.6.0", "0.6.9"] {
    check("\(old) doesn’t know the lasting choice", status { $0.version = old }.needsServiceUpdate)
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
    $0.mode = .on
    $0.power = "battery"
    $0.pendingSleepDisabled = false
}
check(
    "the reason for a pause is known before the release is confirmed",
    pausing.title == "끄는 중" && pausing.pause?.title == "배터리 부족으로 중지됨" && pausing.pause?.note == "전원을 연결하면 다시 켜짐")
check(
    "a safety stop pauses only what the user chose",
    [(KeepMode.off, "AC"), (.auto, "battery")].allSatisfy { mode, power in
        status {
            ($0.phase, $0.mode, $0.power) = ("thermal", mode, power)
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
    status {
        $0.lidClosed = true
        $0.displayHeld = false
        $0.displayRequested = false
    },
    status { $0.power = "battery" }, status { $0.discharging = true },
    status { $0.settingsError = "malformed" }, status { $0.sleepDisabled = nil }, status { $0.phase = "thermal" },
    status { $0.pendingSleepDisabled = false }, pending, foreign, releasing, failedDisplay,
]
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
report["mode"] = "on"
report["mode_until"] = 1_800_000_000
report["battery_floor"] = 35
report["clamshell_sleeps"] = false
report["closed_hours"] = 8
report["lock_on_open"] = true
report["grace_remaining_s"] = 12
report["readings"] = ["charging": true, "minutes": NSNull(), "celsius": 31, "watts": 19, "charger_watts": 94]
let chosen = try loadReport()
check(
    "read the measurements",
    chosen.closedHours == 8 && chosen.charging == true && chosen.minutes == nil && chosen.celsius == 31
        && chosen.watts == 19 && chosen.chargerWatts == 94)
check("read the lock and the wait", chosen.lockOnOpen && chosen.graceSeconds == 12)
report.removeValue(forKey: "lock_on_open")
report["grace_remaining_s"] = NSNull()
check("an older service doesn’t lock", try !loadReport().lockOnOpen && loadReport().graceSeconds == nil)
report["readings"] = "?"
report["closed_hours"] = 13
check("measurements may be missing", try loadReport().closedHours == 4 && loadReport().celsius == nil)
check(
    "read the choice",
    chosen.mode == .on && chosen.floor == 35 && chosen.until == Date(timeIntervalSince1970: 1_800_000_000)
        && chosen.clamshellSleeps == false)
report["battery_floor"] = 5
report["mode"] = "always"
report["mode_until"] = NSNull()
check(
    "unknown values read as the defaults",
    try loadReport().floor == 20 && loadReport().mode == .auto && loadReport().until == nil)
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

// The lasting choice and a timer, by supply.
for (mode, plugged, battery) in [(KeepMode.off, false, false), (.auto, true, false), (.on, true, true)] {
    for (power, stays) in [("AC", plugged), ("battery", battery)] {
        var s = status {
            $0.mode = mode
            $0.power = power
        }
        check("\(mode) on \(power)", s.keepsAwake == stays)
        s.until = Date(timeIntervalSinceNow: 60)
        check("a timer outranks \(mode) on \(power)", s.keepsAwake)
    }
}
var draining = status {
    $0.mode = .on
    $0.power = "battery"
    $0.discharging = true
    $0.battery = 35
    $0.floor = 35
}
check("a cutoff at the battery level still holds", draining.keepsAwake)
draining.floor = 40
check("raising the cutoff above the battery level ends the hold", !draining.keepsAwake)

let now = Date()
func left(_ seconds: Double) -> Int? { status { $0.until = now.addingTimeInterval(seconds) }.minutesLeft(at: now) }
check(
    "a started minute still counts", left(1) == 1 && left(60) == 1 && left(61) == 2 && left(0) == nil && left(-5) == nil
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
var wanted = Choice(ready)
wanted.mode = .off
var waiting = PendingChoice()
check("nothing pending", waiting.shown(over: ready, now: start) == ready)
waiting.set(wanted, now: start)
let optimistic = waiting.shown(over: ready, now: start.advanced(by: .seconds(1)))
check("show the choice, keep the reported hold", optimistic.mode == .off && optimistic.holding)
check("give up after five seconds", waiting.shown(over: ready, now: start.advanced(by: .seconds(5))).mode == .auto)
waiting.set(wanted, now: start)
_ = waiting.shown(over: wanted.applied(to: ready), now: start)
check("a confirmed choice stops overriding", waiting.shown(over: ready, now: start).mode == .auto)
wanted.until = now
var close = wanted.applied(to: ready)
close.until = now.addingTimeInterval(9)
check("the service may round the end of a timer", wanted.matches(close))
close.until = now.addingTimeInterval(60)
check("another timer is another choice", !wanted.matches(close))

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
