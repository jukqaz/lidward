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
    var settingsError: String?
    var version: String?
    var thermalPressure: Int?
    /// Why it is on: “timer”, “on” without an end, “ac”, or “trigger” for one
    /// the app checks.
    var reason: String?
    /// Services before 0.9 don’t report it. Nothing can be chosen there.
    var choice = Choice()
    /// One of the app’s triggers is met, as far as the service knows.
    var met = false
    /// The user turned it off, so power has to come back before it counts.
    var powerMuted = false
    /// When that was, for the triggers the app checks.
    var offAt: Int?
    /// Minutes awake on battery with the lid closed, towards the limit.
    var closedMinutes = 0
    /// The triggers that are met, by name.
    var triggers: [String] = []
    /// Hot enough for the notification the user chose.
    var heatNotice = false
    /// Until it turns off because its triggers ended.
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
        s.settingsError = o["settings_error"] as? String
        s.reason = o["reason"] as? String
        let choice = o["conditions"] as? [String: Any] ?? [:]
        s.choice = Choice.read(choice)
        if let until = choice["met_until"] as? NSNumber { s.met = until.doubleValue > Date().timeIntervalSince1970 }
        s.powerMuted = o["power_muted"] as? Bool ?? false
        s.offAt = choice["off_at"] as? Int
        s.closedMinutes = o["closed_min"] as? Int ?? 0
        s.heatNotice = o["heat_notice"] as? Bool ?? false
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
    var wantsHold: Bool { phase == "holding" || phase == "grace" }
    /// The display is as the user wants it: kept on, or free to sleep.
    var displaySettled: Bool { displayHeld || (wantsHold && displayRequested == false) }
    // The global flag can be effective while a different setting owns it.
    // Display management follows the service's own display assertion.
    var holding: Bool { running && wantsHold && sleepDisabled == true }
    var protecting: Bool { ["thermal", "battery-low", "closed-limit"].contains(phase) }
    /// Older services ignore the conditions file.
    var canChoose: Bool { running && !needsServiceUpdate && !serviceVersionUnknown }
    /// The user's choice asks for a hold on this supply. An unknown supply
    /// doesn't end one.
    var wanted: Bool {
        choice.manual || (choice.onPower && !powerMuted && power != "battery") || (choice.others && met)
    }
    /// Whether the service would hold with these choices.
    var keepsAwake: Bool {
        if discharging, let battery, battery < choice.floor { return false }
        if lidClosed == true, power == "battery", choice.closedHours > 0, closedMinutes >= choice.closedHours * 60 {
            return false
        }
        return wanted
    }
    /// Letting go now puts the Mac to sleep before anyone opens the lid.
    var sleepsAtOnce: Bool { lidClosed == true && clamshellSleeps != false }
    func minutesLeft(at now: Date = Date()) -> Int? {
        guard let until = choice.until, until > now else { return nil }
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
