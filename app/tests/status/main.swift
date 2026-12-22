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

check("confirmed hold", ready.holding && ready.title == "덮어도 계속 켜져 있습니다" && ready.updateWaitReason == nil)
check("service absent", DaemonStatus().serviceAction == "전원 서비스 설치…" && !DaemonStatus().holding)
check("stale service hides old power", status { $0.fresh = false }.summary == "지금 상태를 확인할 수 없습니다")
check("needs service update on 0.4.6", status { $0.version = "0.4.6" }.needsServiceUpdate)
check("0.5.0 needs the power transition fixes", status { $0.version = "0.5.0" }.needsServiceUpdate)
check("0.5.1 needs protection fixes", status { $0.version = "0.5.1" }.needsServiceUpdate)
check("0.5.2 needs closed service replacement", status { $0.version = "0.5.2" }.needsServiceUpdate)
check("0.5.3 still runs the old service", status { $0.version = "0.5.3" }.needsServiceUpdate)
check("0.5.4 needs restart protection", status { $0.version = "0.5.4" }.needsServiceUpdate)
check("0.5.5 ignores conditions", status { $0.version = "0.5.5" }.needsServiceUpdate)
check("do not downgrade a newer service", !status { $0.version = "0.7.0" }.needsServiceUpdate)
check("ambiguous versions cannot force a reinstall", !status { $0.version = "0.5-beta" }.needsServiceUpdate)
let current = DaemonStatus.minimumServiceVersion
for version in [nil, "", "broken", "1.2", "0.01.2", "0.5.1\n"] {
    let invalid = status { $0.version = version }
    check(
        "unreadable service version has a warning without a privileged action: \(String(describing: version))",
        invalid.serviceVersionUnknown && invalid.title == "서비스 버전을 알 수 없습니다" && !invalid.canChoose
            && invalid.serviceAction == nil
            && invalid.versionLabel(appVersion: current) == "앱 \(current) · 서비스 버전 미확인"
            && invalid.updateWaitReason != nil && MenuBarIcon.glyph(for: invalid) == .alert)
}
check("one version label when equal", ready.versionLabel(appVersion: current) == "앱·서비스 \(current)")
for invalid in ["", "1.1", "-1.0.0", "+1.0.0", "v0.4.0", "01.0.0", "0..4.6", "1.1.1.dev"] {
    check("strict release version \(invalid)", LidwardVersion.isOlder(invalid, than: "2.0.0") == nil)
}
let pending = status {
    $0.sleepDisabled = false
    $0.pendingSleepDisabled = true
}
check("a request alone is not a confirmed hold", !pending.holding && pending.issue == "잠자기 방지를 켜고 있습니다")
let effective = status { $0.owned = false }
check(
    "effective external hold keeps display management without claiming ownership",
    effective.holding && effective.externalHold && effective.title.contains("다른 앱")
        && MenuBarIcon.glyph(for: effective) == .alert && effective.updateWaitReason == nil)
let foreign = status {
    $0.owned = false
    $0.phase = "off"
}
check(
    "external hold after release explains the conflict",
    !foreign.holding && foreign.title.contains("다른 앱") && foreign.updateWaitReason?.contains("Lidward 이외") == true)
let unknownOwner = status { $0.owned = nil }
check(
    "missing ownership is not a confirmed external hold",
    !unknownOwner.externalHold && unknownOwner.title.contains("출처"))
let overheated = status {
    $0.phase = "thermal"
    $0.power = "unknown"
    $0.sleepDisabled = false
    $0.displayRequested = false
    $0.displayHeld = false
}
check("heat has priority even with missing power", overheated.title == "뜨거워서 잠시 멈췄습니다" && overheated.issue == nil)
let releasing = status {
    $0.phase = "thermal"
    $0.pendingSleepDisabled = false
}
check("unconfirmed release", releasing.title == "잠자기 방지를 풀고 있습니다")
let failedDisplay = status { $0.displayHeld = false }
check("separate display failure", failedDisplay.holding && failedDisplay.title == "화면이 잠길 수 있습니다")
let noPower = status { $0.power = "?" }
check("unknown power is not battery", noPower.title == "전원 상태를 알 수 없습니다" && noPower.summary.hasPrefix("전원 미확인"))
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
    $0.version = "0.5.3"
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
    { $0.version = "0.5.4" }, { $0.version = nil }, { $0.displayRequested = true },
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
    }.updateWaitReason == "전원을 연결해 주세요.")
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
check("latest five, newest first", logs.complete && logs.events.count == 5 && logs.events.first?.title == "잠자기 방지 해제")
check("no raw output in the menu", logs.events.allSatisfy { !$0.title.contains("private") })
let folded = LogEvent.read([line("sleep", 7), line("sleep", 6), line("system_sleep", 8)].joined(separator: "\n"))
check("sleep request differs from observed wake", folded.events.map(\.title) == ["Mac이 잠자기에서 깨어남", "Mac 잠자기 요청"])
let tie = LogEvent.read([line("power", 2, message: "power: AC"), line("holding", 2)].joined(separator: "\n"))
check("keep original sequence for equal timestamps", tie.events.map(\.title) == ["잠자기 방지 요청", "전원 연결됨"])
check(
    "empty logs are distinct from failure", LogEvent.read("").complete && !LogEvent.read("", commandOK: false).complete)
let partial = LogEvent.read(line("start", 1) + "\nmalformed")
check("partial output is visible and marked", !partial.complete && partial.events.count == 1)
check(
    "routine samples are hidden",
    ["phase", "inputs", "snapshot"].allSatisfy { LogEvent.read(line($0, 0)).events.isEmpty })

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
check(
    "a malformed version cannot be shown verbatim",
    try loadReport().versionLabel(appVersion: current).hasSuffix("서비스 버전 미확인"))
report["version"] = current
report["triggers"] = ["ac", "task", "process:ffmpeg"]
report["task"] = String(repeating: "x", count: 400)
report["mode_until"] = 1_800_000_000
report["battery_floor"] = 35
let chosen = try loadReport()
check(
    "read conditions and ignore unknown ones",
    chosen.conditions == ["ac", "task"] && chosen.task?.count == 40 && chosen.floor == 35
        && chosen.until == Date(timeIntervalSince1970: 1_800_000_000))
report["battery_floor"] = 5
report["task"] = NSNull()
report["mode_until"] = NSNull()
check(
    "no task, no timer, safe floor",
    try loadReport().floor == 20 && loadReport().task == nil && loadReport().until == nil)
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

let choice = status { $0.toggle("ac", false) }
check("switching the last condition off ends the reason to stay awake", ready.keepsAwake && !choice.keepsAwake)
check("power alone does not keep a battery Mac awake", !status { $0.power = "battery" }.keepsAwake)
var timed = choice
timed.toggle("timer", true)
timed.until = Date()
check("a timer keeps it awake on any supply", timed.keepsAwake)
timed.power = "battery"
timed.discharging = true
timed.battery = 35
timed.floor = 35
check("a cutoff at the battery level still holds", timed.keepsAwake)
timed.floor = 40
check("raising the cutoff above the battery level ends the hold", !timed.keepsAwake)
timed.toggle("timer", false)
check("ending the timer drops its time", timed.conditions.isEmpty && timed.until == nil)

let working = status {
    $0.power = "battery"
    $0.conditions = ["ac", "task"]
    $0.task = "Codex"
}
func after(_ change: (inout DaemonStatus) -> Void = { _ in }) -> Bool {
    var now = working
    now.task = nil
    change(&now)
    return now.taskEnded(since: working)
}
check("the battery choice ends with its task", after() && !working.taskEnded(since: working))
for change in [
    { $0.power = "AC" }, { $0.conditions = ["ac"] }, { $0.pid = 7 }, { $0.fresh = false }, { $0.task = "make" },
] as [(inout DaemonStatus) -> Void] {
    check("other changes keep the battery choice", !after(change))
}
var (paused, resumed) = (working, working)
(paused.phase, paused.sleepDisabled, resumed.task) = ("thermal", false, nil)
check("a safety stop keeps the battery choice", !resumed.taskEnded(since: paused))

// Agents at work, in a home folder of our own.
let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let claude = home.appendingPathComponent(".claude/projects/-tmp-app/one/subagents")
let codex = home.appendingPathComponent(".codex/sessions/2026/12/22")
for folder in [claude, codex] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
func touch(_ file: URL, _ age: TimeInterval) throws {
    try Data("{}".utf8).write(to: file)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: file.path)
}
func found() -> String? { Agents.working(home: home) { [] } }
let (log, rollout) = (claude.appendingPathComponent("a.jsonl"), codex.appendingPathComponent("rollout.jsonl"))
check(
    "no agent without logs", found() == nil && Agents.working(home: home.appendingPathComponent("none")) { [] } == nil)
try touch(log, 400)
try touch(rollout, 400)
try touch(claude.appendingPathComponent("notes.txt"), 0)
check("a silent log is not a working agent", found() == nil)
try touch(rollout, 200)
check("a recent log is a working agent", found() == "Codex")
try touch(log, 5)
check("nested logs count", found() == "Claude Code")
let linked = home.appendingPathComponent("linked")
try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
try FileManager.default.createSymbolicLink(
    at: linked.appendingPathComponent(".claude"), withDestinationURL: home.appendingPathComponent(".claude"))
check("linked folders count", Agents.working(home: linked) { [] } == "Claude Code")
try touch(log, 400)
try touch(rollout, 400)

func tools(_ text: String) -> [Agents.Tool] { text.split(separator: "\n").compactMap { Agents.Tool(line: $0) } }
let parsed = tools("  12     1 03-02:01:09 /opt/My Tools/claude \n 40 12 01:05 -zsh\nbroken line\n 41 12 x:05 zsh")
check(
    "read process ages and paths with spaces",
    parsed == [
        Agents.Tool(pid: 12, parent: 1, age: 266_469, path: "/opt/My Tools/claude"),
        Agents.Tool(pid: 40, parent: 12, age: 65, path: "-zsh"),
    ] && parsed[0].agent == "Claude Code" && parsed[1].name == "zsh")
let agent = "10 1 02:00:00 /Users/me/.local/share/claude/versions/2.1.0\n20 1 02:00:00 /opt/codex-aarch64\n"
for (line, name) in [
    ("30 10 10:00 /bin/zsh", "Claude Code"), ("30 20 10:00 /bin/bash", "Codex"),
    // A helper from the start, a day-long server, another tool and a shell of its own.
    ("30 10 01:59:50 /bin/sh", nil), ("30 10 01:10:00 /bin/zsh", nil), ("30 10 10:00 /usr/bin/node", nil),
    ("30 1 10:00 /bin/zsh", nil),
] as [(String, String?)] {
    let list = tools(agent + line)
    check("a running command: \(line)", list.count == 3 && Agents.working(home: home) { list } == name)
}
let told = home.appendingPathComponent("working.json")
Agents.tell("Claude Code", at: told.path)
let sent = try JSONSerialization.jsonObject(with: Data(contentsOf: told)) as? [String: Any]
check(
    "the report has a name and a time",
    sent?.count == 2 && sent?["name"] as? String == "Claude Code"
        && abs((sent?["at"] as? Double ?? 0) - Date().timeIntervalSince1970) < 5)
Agents.tell("Codex", at: home.appendingPathComponent("missing/working.json").path)
try FileManager.default.removeItem(at: home)

let invalid = LidwardCLI.exec("/usr/bin/printf", ["\\377"])
check("malformed command output is not an empty success", !invalid.ok)
let output = LidwardCLI.exec("/usr/bin/printf", ["%090000d", "1"], timeout: 5)
check("read large CLI output before waiting", output.ok && output.output.count == 90000)
let start = Date()
let timeout = LidwardCLI.exec("/bin/sh", ["-c", "trap '' TERM; /bin/sleep 3; exit 0"], timeout: 0.25)
check("time out even when TERM is ignored", !timeout.ok && Date().timeIntervalSince(start) < 2)
let inherited = LidwardCLI.exec("/bin/sh", ["-c", "/bin/sleep 3 & exit 0"], timeout: 0.25)
check("a grandchild holding the pipe cannot block the queue", !inherited.ok && Date().timeIntervalSince(start) < 2)
check("next command still runs", LidwardCLI.exec("/usr/bin/true", []).ok)
exit(failed == 0 ? 0 : 1)
