import Foundation
import System

let statusPath = "/var/run/lidward/status.json"
let logDir = "/var/log/lidward"

struct DaemonStatus: Equatable {
    var fresh = false
    var installed = false
    var pid: Int?
    var phase = "unknown"
    var sleepDisabled: Bool?
    var pendingSleepDisabled: Bool?
    var owned: Bool?
    var power = "?"
    var battery: Int?
    var discharging = false
    var lidClosed: Bool?
    var displayHeld = false
    var displayRequested: Bool?
    var displayHold = "always"
    var settingsError: String?
    var version: String?
    var thermalPressure: Int?
    /// Names of the conditions that are switched on: ac, task, timer.
    var conditions = ["ac"]
    /// The running task the service is waiting for.
    var task: String?
    var until: Date?
    var floor = 20

    /// Status is polled on the main thread. A pipe or huge status file
    /// must not freeze the menu while the service is being repaired.
    private static func readFile(_ path: String, limit: Int) -> Data? {
        // Only a regular file (the type is read without following a link).
        // If it is swapped after this check, the open still refuses a link
        // and never waits, and the read stops one byte past the limit.
        let type = try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType
        let options: FileDescriptor.OpenOptions = [.nonBlocking, .noFollow, .closeOnExec]
        guard type == .typeRegular,
            let fd = try? FileDescriptor.open(FilePath(path), .readOnly, options: options)
        else { return nil }
        let file = FileHandle(fileDescriptor: fd.rawValue, closeOnDealloc: true)
        let data: Data
        do { data = try file.read(upToCount: limit + 1) ?? Data() } catch { return nil }
        return data.count <= limit ? data : nil
    }

    /// Signal zero checks existence without disturbing the service. A live
    /// root daemon normally denies our user permission to send signals.
    private static func processExists(_ value: Int?) -> Bool {
        guard let value, let pid = pid_t(exactly: value), pid > 1 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    static func load(path: String = statusPath, cliPath: String = LidwardCLI.path) -> DaemonStatus {
        var s = DaemonStatus()
        s.installed = FileManager.default.fileExists(atPath: cliPath)
        guard let data = readFile(path, limit: 128 * 1024),
            let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return s }
        let updated = (o["updated_at"] as? NSNumber)?.doubleValue ?? 0
        s.pid = o["pid"] as? Int
        s.fresh =
            abs(Date().timeIntervalSince1970 - updated) <= 30
            && processExists(s.pid) && o["dry_run"] as? Bool == false && o["discharging"] is Bool
        s.sleepDisabled = o["sleep_disabled"] as? Bool
        s.pendingSleepDisabled = o["pending_sleep_disabled"] as? Bool
        if let owned = o["owned"] as? NSNumber, CFGetTypeID(owned) == CFBooleanGetTypeID() {
            s.owned = owned.boolValue
        }
        s.phase = o["phase"] as? String ?? s.phase
        s.version = o["version"] as? String
        if let pressure = o["thermal_pressure"] as? NSNumber, CFGetTypeID(pressure) != CFBooleanGetTypeID() {
            s.thermalPressure = pressure as? Int
        }
        s.power = o["power"] as? String ?? s.power
        if let value = o["battery_percent"] as? Int, (0...100).contains(value) { s.battery = value }
        s.discharging = o["discharging"] as? Bool ?? false
        s.lidClosed = o["lid_closed"] as? Bool
        s.displayHeld = o["display_held"] as? Bool ?? false
        s.displayRequested = o["display_requested"] as? Bool
        s.displayHold = o["display_hold"] as? String ?? s.displayHold
        s.settingsError = o["settings_error"] as? String
        if let on = o["triggers"] as? [String] { s.conditions = on.filter { ["ac", "task", "timer"].contains($0) } }
        if let name = o["task"] as? String, !name.isEmpty { s.task = String(name.prefix(40)) }
        s.until = (o["mode_until"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        if let value = o["battery_floor"] as? Int, (10...50).contains(value) { s.floor = value }
        return s
    }

    var running: Bool { installed && fresh }
    var showsLidDimming: Bool { displayHold == "always" || displayHold == "lid-closed" }
    var showsIdleDimming: Bool { displayHold == "always" }
    var canSetIdleDimming: Bool { running && showsIdleDimming && phase != "off" }
    var wantsHold: Bool { phase == "holding" || phase == "grace" }
    // The global flag can be effective while a different setting owns it.
    // Display management follows the service's own display assertion.
    var holding: Bool { running && wantsHold && sleepDisabled == true }
    var protecting: Bool { ["thermal", "battery-low", "closed-limit"].contains(phase) }
    /// Older services ignore the conditions file.
    var canChoose: Bool { running && !needsServiceUpdate && !serviceVersionUnknown }
    /// Whether the service would still hold with these choices.
    var keepsAwake: Bool {
        if discharging, let battery, battery < floor { return false }
        return (conditions.contains("ac") && power == "AC") || (conditions.contains("task") && task != nil)
            || conditions.contains("timer")
    }
    mutating func toggle(_ condition: String, _ on: Bool) {
        conditions.removeAll { $0 == condition }
        if on { conditions.append(condition) }
        if condition == "timer" && !on { until = nil }
    }
    /// When the timer ends, like “오후 3:20”. It never runs longer than a day.
    var clock: String? {
        guard conditions.contains("timer"), let until else { return nil }
        var parts = Locale.Components(locale: .current)
        parts.languageComponents = .init(languageCode: Language.korean ? .korean : .english)
        parts.hourCycle = Locale.current.hourCycle
        return until.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(components: parts)))
    }
    var batteryChoice: String {
        if let clock { return tr("\(clock)까지", "Until \(clock)") }
        return conditions.contains("task") ? tr("작업이 끝날 때까지", "Until task ends") : tr("잠자기", "Sleep")
    }
    /// The task that kept the Mac awake on battery is over. A restarted
    /// service or a safety stop also shows no task for a while.
    func taskEnded(since old: DaemonStatus) -> Bool {
        running && old.holding && old.pid == pid && old.task != nil && task == nil && power == "battery"
            && conditions.contains("task")
    }
    var externalHold: Bool { running && sleepDisabled == true && pendingSleepDisabled == nil && owned == false }

    func versionLabel(appVersion: String) -> String {
        let service: String
        if !installed {
            service = tr("미설치", "not installed")
        } else if fresh, let version, !serviceVersionUnknown {
            if version == appVersion { return tr("앱·서비스 \(appVersion)", "App and service \(appVersion)") }
            service = version
        } else {
            service = tr("버전 미확인", "version unknown")
        }
        return tr("앱 \(appVersion) · 서비스 \(service)", "App \(appVersion) · Service \(service)")
    }

    // First release with the current service. The signing preflight verifies
    // that the service sources and dependencies still match this release.
    static let minimumServiceVersion = "0.6.1"

    private var olderService: Bool? {
        version.flatMap { LidwardVersion.isOlder($0, than: Self.minimumServiceVersion) }
    }
    var needsServiceUpdate: Bool { running && olderService == true }
    var serviceVersionUnknown: Bool { running && olderService == nil }
    static var versionHelp: String {
        tr(
            "전원 서비스 버전을 읽을 수 없습니다. 잠시 후 다시 확인하세요. 버전을 확인하기 전에는 교체하지 않습니다.",
            "The power service version can’t be read. Try again shortly. It won’t be replaced until the version is known."
        )
    }

    var serviceWaitReason: String? {
        var report = self
        // The new service ignores settings left by releases before 0.5.4.
        if lidClosed == false, let version, LidwardVersion.isOlder(version, than: "0.5.4") == true {
            report.settingsError = nil
        }
        if let reason = report.updateWaitReason { return reason }
        if lidClosed == true {
            guard let thermalPressure, let battery else {
                return tr("발열과 배터리 상태를 확인하고 있습니다.", "Checking temperature and battery.")
            }
            if !(0...2).contains(thermalPressure) {
                return tr("발열이 가라앉은 뒤 업데이트할 수 있습니다.", "Wait until your Mac cools down.")
            }
            if battery < 20 { return tr("배터리를 20% 이상 충전하세요.", "Charge the battery to at least 20%.") }
        }
        return nil
    }

    var updateWaitReason: String? {
        guard installed else { return tr("서비스를 먼저 설치하세요.", "Install the service first.") }
        guard running else { return tr("서비스 응답을 기다리고 있습니다.", "Waiting for the service.") }
        if serviceVersionUnknown { return Self.versionHelp }
        guard power == "AC" || power == "battery", let lidClosed else {
            return tr("전원과 덮개 상태를 확인하고 있습니다.", "Checking power and lid.")
        }
        if power == "battery" { return tr("전원을 연결해 주세요.", "Connect power first.") }
        if discharging { return tr("전원이 연결돼도 배터리가 줄고 있습니다.", "The battery is draining despite the charger.") }
        if settingsError != nil { return tr("설정 파일 오류를 먼저 해결해 주세요.", "Fix the settings error first.") }
        if externalHold && (lidClosed || !wantsHold) {
            return tr("Lidward 이외의 잠자기 방지 설정을 확인해 주세요.", "Another app is blocking sleep. Check it first.")
        }
        guard pendingSleepDisabled == nil, issue == nil,
            lidClosed ? (phase == "holding" && displayHeld) : ["holding", "released", "off"].contains(phase)
        else { return tr("잠자기 방지와 화면 설정을 확인하고 있습니다.", "Checking the sleep and screen settings.") }
        return nil
    }

    var issue: String? {
        guard running else { return nil }
        if phase == "unknown-power" || (power != "AC" && power != "battery" && !protecting) {
            return tr("전원 상태를 알 수 없습니다", "Can’t read the power state")
        }
        guard let sleepDisabled else { return tr("잠자기 설정을 알 수 없습니다", "Can’t read the sleep setting") }
        if wantsHold && !sleepDisabled { return tr("잠자기 방지를 켜고 있습니다", "Turning on…") }
        if serviceVersionUnknown { return tr("서비스 버전을 알 수 없습니다", "Unknown service version") }
        if sleepDisabled && pendingSleepDisabled == nil && owned == nil {
            return tr("잠자기 방지 출처를 모릅니다", "Unknown app blocks sleep")
        }
        if !wantsHold && sleepDisabled {
            if externalHold { return Self.external }
            return pendingSleepDisabled == false
                ? tr("잠자기 방지를 풀고 있습니다", "Turning off…") : tr("잠자기 방지가 남아 있습니다", "Sleep is still blocked")
        }
        if !displayHeld && (holding || displayRequested == true) {
            return tr("화면이 잠길 수 있습니다", "The screen may lock")
        }
        if displayHeld && displayRequested == false { return tr("화면 유지를 풀고 있습니다", "Releasing the screen") }
        if settingsError != nil { return tr("설정을 읽지 못했습니다", "Can’t read the settings") }
        return nil
    }

    private static var external: String { tr("다른 앱이 잠자기를 막습니다", "Another app blocks sleep") }

    var title: String {
        if !installed { return tr("전원 서비스를 설치하세요", "Install the power service") }
        if !fresh { return tr("전원 서비스가 멈췄습니다", "Power service stopped") }
        if let issue { return issue }
        if externalHold { return Self.external }
        switch phase {
        case "holding": return tr("덮어도 계속 켜져 있습니다", "Stays on with the lid closed")
        case "released", "off": return tr("덮으면 잠듭니다", "Sleeps when closed")
        case "battery-low": return tr("배터리가 부족해 멈췄습니다", "Paused to save battery")
        case "thermal": return tr("뜨거워서 잠시 멈췄습니다", "Paused to cool down")
        case "closed-limit": return tr("4시간이 지나 멈췄습니다", "Paused after 4 hours")
        default: return tr("상태를 확인하고 있습니다", "Checking…")
        }
    }

    var summary: String {
        if !installed { return tr("덮은 Mac을 켜 두는 데 필요합니다", "Needed to keep a closed Mac on") }
        guard fresh else { return tr("지금 상태를 확인할 수 없습니다", "The current state is unknown") }
        if issue == nil {
            switch phase {
            case "thermal": return tr("식으면 다시 켜 둡니다", "Stays on again once it cools")
            case "battery-low":
                let left = battery.map { tr("\($0)% 남음 · ", "\($0)% left · ") } ?? ""
                return left + tr("충전하면 다시 켜 둡니다", "Stays on again when charged")
            case "closed-limit": return tr("덮개를 열거나 충전하면 다시 켜 둡니다", "Open the lid or plug in to go on")
            case "holding", "grace", "released", "off":
                if externalHold { return tr("Lidward를 꺼도 잠들지 않습니다", "It won’t sleep even without Lidward") }
                if !(power == "AC" && discharging) { return next }
            default: break
            }
        }
        let source =
            power == "AC"
            ? (discharging ? tr("전원 연결됨 · 방전 중", "Plugged in, draining") : tr("전원 연결됨", "Plugged in"))
            : power == "battery" ? tr("배터리 사용 중", "On battery") : tr("전원 미확인", "Power unknown")
        guard let battery else { return source }
        return power == "AC" && !discharging
            ? source + tr(" · 배터리 \(battery)%", " · Battery \(battery)%") : "\(source) · \(battery)%"
    }

    /// What would change the state in the title.
    private var next: String {
        let (plugged, waits) = (power == "AC", conditions.contains("task"))
        if holding && plugged && conditions.contains("ac") {
            if let clock { return tr("충전기를 빼도 \(clock)까지 켜 둡니다", "Until \(clock) even when unplugged") }
            if !waits { return tr("충전기를 빼면 잠듭니다", "Sleeps when unplugged") }
            return task == nil
                ? tr("진행 중인 작업이 없어 충전기를 빼면 잠듭니다", "No task running: sleeps when unplugged")
                : tr("충전기를 빼도 작업이 끝날 때까지 켜 둡니다", "Until the task ends even when unplugged")
        }
        if holding, let clock { return tr("\(clock)까지 켜 둔 뒤 잠듭니다", "Sleeps after \(clock)") }
        if holding, let name = task?.prefix(20) {
            return tr("\(name) 작업이 끝나면 잠듭니다", "Sleeps when \(name) is done")
        }
        if waits && task == nil { return tr("진행 중인 작업이 없습니다", "No task is running") }
        return plugged
            ? tr("켜 두려면 ‘충전 중’에서 고르세요", "Choose under “Charger” to stay on")
            : tr("켜 두려면 ‘배터리’에서 고르세요", "Choose under “Battery” to stay on")
    }

    var serviceAction: String? {
        if !installed { return tr("전원 서비스 설치…", "Install Power Service…") }
        if !fresh { return tr("전원 서비스 복구…", "Repair Power Service…") }
        return needsServiceUpdate ? tr("전원 서비스 업데이트…", "Update Power Service…") : nil
    }
}
