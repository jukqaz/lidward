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
    var externalHold: Bool { running && sleepDisabled == true && pendingSleepDisabled == nil && owned == false }

    func versionLabel(appVersion: String) -> String {
        let service: String
        if !installed {
            service = "미설치"
        } else if fresh, let version, !serviceVersionUnknown {
            if version == appVersion { return "앱·서비스 \(appVersion)" }
            service = version
        } else {
            service = "버전 미확인"
        }
        return "앱 \(appVersion) · 서비스 \(service)"
    }

    // First release with the current service. The signing preflight verifies
    // that the service sources and dependencies still match this release.
    static let minimumServiceVersion = "0.5.5"

    private var olderService: Bool? {
        version.flatMap { LidwardVersion.isOlder($0, than: Self.minimumServiceVersion) }
    }
    var needsServiceUpdate: Bool { running && olderService == true }
    var serviceVersionUnknown: Bool { running && olderService == nil }
    static let versionHelp = "전원 서비스 버전을 읽을 수 없습니다. 잠시 후 다시 확인하세요. 버전을 확인하기 전에는 교체하지 않습니다."

    var serviceWaitReason: String? {
        var report = self
        // The new service ignores settings left by releases before 0.5.4.
        if lidClosed == false, let version, LidwardVersion.isOlder(version, than: "0.5.4") == true {
            report.settingsError = nil
        }
        if let reason = report.updateWaitReason { return reason }
        if lidClosed == true {
            guard let thermalPressure, let battery else { return "발열과 배터리 상태를 확인하고 있습니다." }
            if !(0...2).contains(thermalPressure) { return "발열이 가라앉은 뒤 서비스를 업데이트할 수 있습니다." }
            if battery < 20 { return "배터리가 20% 이상 충전되면 서비스를 업데이트할 수 있습니다." }
        }
        return nil
    }

    var updateWaitReason: String? {
        guard installed else { return "서비스를 먼저 설치하세요." }
        guard running else { return "서비스 응답을 기다리고 있습니다." }
        if serviceVersionUnknown { return Self.versionHelp }
        guard power == "AC" || power == "battery", let lidClosed else { return "전원과 덮개 상태를 확인하고 있습니다." }
        if power == "battery" { return "전원을 연결해 주세요." }
        if discharging { return "전원이 연결돼도 배터리가 줄고 있습니다." }
        if settingsError != nil { return "서비스 설정 오류를 먼저 해결해 주세요." }
        if externalHold && (lidClosed || !wantsHold) { return "Lidward 이외의 잠자기 방지 설정을 확인해 주세요." }
        guard pendingSleepDisabled == nil, issue == nil,
            lidClosed ? (phase == "holding" && displayHeld) : ["holding", "released", "off"].contains(phase)
        else { return "잠자기 방지와 화면 설정을 확인하고 있습니다." }
        return nil
    }

    var issue: String? {
        guard running else { return nil }
        if phase == "unknown-power"
            || (power != "AC" && power != "battery" && phase != "thermal" && phase != "battery-low")
        {
            return "전원 확인 불가"
        }
        guard let sleepDisabled else { return "잠자기 방지 미확인" }
        if wantsHold && !sleepDisabled { return "잠자기 방지 적용 중" }
        if serviceVersionUnknown { return "서비스 버전 미확인" }
        if sleepDisabled && pendingSleepDisabled == nil && owned == nil { return "잠자기 방지 출처 미확인" }
        if !wantsHold && sleepDisabled {
            if externalHold { return "외부 설정으로 잠자기 방지 중" }
            return pendingSleepDisabled == false ? "잠자기 방지 해제 중" : "잠자기 방지 켜짐"
        }
        if let displayRequested, displayRequested != displayHeld {
            return displayRequested ? "화면 유지 실패" : "화면 유지 해제 중"
        }
        if settingsError != nil { return "서비스 설정 오류" }
        return nil
    }

    var title: String {
        if !installed { return "서비스 설치 필요" }
        if !fresh { return "서비스 응답 없음" }
        if let issue { return issue }
        if externalHold { return "외부 설정으로 잠자기 방지 중" }
        switch phase {
        case "holding": return "잠자기 방지 중"
        case "released", "off": return "잠자기 허용"
        case "battery-low": return "배터리 보호"
        case "thermal": return "발열 보호"
        case "grace": return "잠자기 대기"
        default: return "상태 확인 중"
        }
    }

    var summary: String {
        if !installed { return "전원을 연결하면 잠자기를 방지합니다" }
        guard fresh else { return "서비스 상태를 확인할 수 없습니다" }
        let source =
            power == "AC"
            ? (discharging ? "전원 연결됨 · 방전 중" : "전원 연결됨")
            : power == "battery" ? "배터리 사용 중" : "전원 미확인"
        let label = power == "battery" || discharging ? "잔량" : "배터리"
        return battery.map { "\(source) · \(label) \($0)%" } ?? source
    }

    var serviceAction: String? {
        if !installed { return "전원 서비스 설치…" }
        if !fresh { return "전원 서비스 복구…" }
        return needsServiceUpdate ? "전원 서비스 업데이트…" : nil
    }
}
