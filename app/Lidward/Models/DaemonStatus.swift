import Foundation
import System

let statusPath = "/var/run/lidward/status.json"

struct DaemonStatus: Equatable {
    var fresh = false
    var installed = false
    var phase = "unknown"
    var sleepDisabled: Bool?
    var pendingSleepDisabled: Bool?
    var refused = false
    var owned: Bool?
    var power = "?"
    var battery: Int?
    var discharging = false
    var lidClosed: Bool?
    var clamshellSleeps: Bool?
    var displayHeld = false
    var displayRequested: Bool?
    var settingsError: String?
    var version: String?
    var thermalPressure: Int?
    var choice = Choice()
    var offAt: Int?
    var powerMuted = false
    var closedMinutes = 0
    var graceSeconds: Int?
    var charging: Bool?
    var minutes: Int?
    var celsius: Int?
    var celsiusMax: Int?

    private static func readFile(_ path: String, limit: Int) -> Data? {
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
        s.fresh =
            abs(Date().timeIntervalSince1970 - updated) <= 30
            && processExists(o["pid"] as? Int) && o["dry_run"] as? Bool == false && o["discharging"] is Bool
        s.installed = s.installed || s.fresh
        s.sleepDisabled = o["sleep_disabled"] as? Bool
        s.pendingSleepDisabled = o["pending_sleep_disabled"] as? Bool
        if let error = o["last_error"] as? String, let at = o["last_error_at"] as? NSNumber {
            s.refused = error.contains("disablesleep") && updated - at.doubleValue <= 10
        }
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
        s.clamshellSleeps = o["clamshell_sleeps"] as? Bool
        s.displayHeld = o["display_held"] as? Bool ?? false
        s.displayRequested = o["display_requested"] as? Bool
        s.settingsError = o["settings_error"] as? String
        let conditions = o["conditions"] as? [String: Any] ?? [:]
        s.choice = Choice.read(conditions)
        s.offAt = conditions["off_at"] as? Int
        s.powerMuted = o["power_muted"] as? Bool ?? false
        s.closedMinutes = o["closed_min"] as? Int ?? 0
        s.graceSeconds = o["grace_remaining_s"] as? Int
        let readings = o["readings"] as? [String: Any] ?? [:]
        s.charging = readings["charging"] as? Bool
        s.minutes = readings["minutes"] as? Int
        s.celsius = readings["celsius"] as? Int
        s.celsiusMax = readings["celsius_max"] as? Int
        return s
    }

    var running: Bool { installed && fresh }
    var wantsHold: Bool { phase == "holding" }
    var displaySettled: Bool { displayHeld || (wantsHold && displayRequested == false) }
    var holding: Bool { running && wantsHold && sleepDisabled == true }
    var protecting: Bool { ["thermal", "battery-low", "closed-limit"].contains(phase) }
    var canChoose: Bool { running && !needsServiceUpdate && !serviceVersionUnknown }
    var wanted: Bool {
        choice.manual || (choice.onPower && !powerMuted && (power != "battery" || graceSeconds != nil))
    }
    var keepsAwake: Bool {
        if discharging, let battery, battery < choice.floor { return false }
        if lidClosed == true, power == "battery", choice.closedHours > 0, closedMinutes >= choice.closedHours * 60 {
            return false
        }
        return wanted && (choice.awakeClosed || !shut)
    }
    func after(_ new: Choice, now: [String] = []) -> DaemonStatus {
        let off = now == ["--for", "off"]
        let same = new.manual == choice.manual && new.onPower == choice.onPower
        var s = self
        s.choice = new
        s.powerMuted = (off || (same && now.isEmpty && powerMuted)) && new.onPower && power != "battery"
        let left = graceSeconds.map { $0 + new.powerWait - choice.powerWait }
        s.graceSeconds = same && !off ? left.flatMap { $0 > 0 ? $0 : nil } : nil
        return s
    }
    var overheated: Bool { (thermalPressure ?? 0) >= 3 }
    var heatLimit: Int { choice.heat - (power == "battery" ? Choice.sooner : 0) }
    private var shut: Bool { lidClosed == true && clamshellSleeps != false }
    var sleepsAtOnce: Bool { shut && !externalHold }
    func secondsLeft(at now: Date = Date()) -> Int? {
        guard let until = choice.until, until > now else { return nil }
        return Int(until.timeIntervalSince(now).rounded(.up))
    }
    var externalHold: Bool { running && sleepDisabled == true && pendingSleepDisabled == nil && owned == false }

    static let minimumServiceVersion = "0.15.0"

    private var olderService: Bool? {
        version.flatMap { LidwardVersion.isOlder($0, than: Self.minimumServiceVersion) }
    }
    var needsServiceUpdate: Bool { running && olderService == true }
    var serviceVersionUnknown: Bool { running && olderService == nil }
    var canOnlyTurnOff: Bool { needsServiceUpdate && holding }
}
