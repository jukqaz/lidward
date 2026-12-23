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
    /// False with an external display: closing the lid doesn’t cause sleep.
    var clamshellSleeps: Bool?
    var displayHeld = false
    var displayRequested: Bool?
    var displayHold = "always"
    var settingsError: String?
    var version: String?
    var thermalPressure: Int?
    var mode = KeepMode.auto
    /// The end of a running timer, which outranks the mode.
    var until: Date?
    var floor = 20
    /// How long a closed Mac may stay on with battery power.
    var closedHours = 4
    /// Services before 0.9 don’t report it and don’t lock.
    var lockOnOpen = false
    /// Until a closed Mac sleeps after its power went away.
    var graceSeconds: Int?
    var charging: Bool?
    /// Until the battery is empty, or full while charging.
    var minutes: Int?
    /// Of the battery.
    var celsius: Int?
    var watts: Int?
    var chargerWatts: Int?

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
        s.clamshellSleeps = o["clamshell_sleeps"] as? Bool
        s.displayHeld = o["display_held"] as? Bool ?? false
        s.displayRequested = o["display_requested"] as? Bool
        s.displayHold = o["display_hold"] as? String ?? s.displayHold
        s.settingsError = o["settings_error"] as? String
        s.mode = (o["mode"] as? String).flatMap(KeepMode.init) ?? .auto
        s.until = (o["mode_until"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        if let value = o["battery_floor"] as? Int, (10...50).contains(value) { s.floor = value }
        if let value = o["closed_hours"] as? Int, (1...12).contains(value) { s.closedHours = value }
        s.lockOnOpen = o["lock_on_open"] as? Bool ?? false
        s.graceSeconds = o["grace_remaining_s"] as? Int
        let readings = o["readings"] as? [String: Any] ?? [:]
        s.charging = readings["charging"] as? Bool
        s.minutes = readings["minutes"] as? Int
        s.celsius = readings["celsius"] as? Int
        s.watts = readings["watts"] as? Int
        s.chargerWatts = readings["charger_watts"] as? Int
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
    /// The user's choice asks for a hold on this supply. An unknown supply
    /// doesn't end one.
    var wanted: Bool { until != nil || mode == .on || (mode == .auto && power != "battery") }
    /// Whether the service would hold with these choices.
    var keepsAwake: Bool {
        if discharging, let battery, battery < floor { return false }
        return wanted
    }
    /// Letting go now puts the Mac to sleep before anyone opens the lid.
    var sleepsAtOnce: Bool { lidClosed == true && clamshellSleeps != false }
    func minutesLeft(at now: Date = Date()) -> Int? {
        guard let until, until > now else { return nil }
        // A minute that has started still counts.
        return Int((until.timeIntervalSince(now) / 60).rounded(.up))
    }
    var externalHold: Bool { running && sleepDisabled == true && pendingSleepDisabled == nil && owned == false }

    // First release with the current service. The signing preflight verifies
    // that the service sources and dependencies still match this release.
    static let minimumServiceVersion = "0.9.0"

    private var olderService: Bool? {
        version.flatMap { LidwardVersion.isOlder($0, than: Self.minimumServiceVersion) }
    }
    var needsServiceUpdate: Bool { running && olderService == true }
    var serviceVersionUnknown: Bool { running && olderService == nil }
}
