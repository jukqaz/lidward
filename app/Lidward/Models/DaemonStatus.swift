import Foundation
import System

let statusPath = "/var/run/lidward/status.json"

struct DaemonStatus: Equatable {
    var fresh = false
    var installed = false
    var pid: Int?
    var phase = "unknown"
    var sleepDisabled: Bool?
    var pendingSleepDisabled: Bool?
    /// macOS just turned the change down. The service keeps trying.
    var refused = false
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
    /// Why it is on: “timer”, “on” without an end, or “ac”.
    var reason: String?
    /// What 0.8 goes by without a running time: "auto" follows the power.
    var mode: String?
    var choice = Choice()
    /// The user turned it off, so power has to come back before it counts.
    var powerMuted = false
    /// Minutes awake on battery with the lid closed, towards the limit.
    var closedMinutes = 0
    /// Until it turns off because the power is gone.
    var graceSeconds: Int?
    var charging: Bool?
    /// Until the battery is empty, or full while charging.
    var minutes: Int?
    /// Of the battery.
    var celsius: Int?
    /// The highest it ever recorded.
    var celsiusMax: Int?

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
        s.reason = o["reason"] as? String
        s.mode = o["mode"] as? String
        s.choice = Choice.read(o["conditions"] as? [String: Any] ?? [:])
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
    /// The display is as the user wants it: kept on, or free to sleep.
    var displaySettled: Bool { displayHeld || (wantsHold && displayRequested == false) }
    // The global flag can be effective while a different setting owns it.
    // Display management follows the service's own display assertion.
    var holding: Bool { running && wantsHold && sleepDisabled == true }
    var protecting: Bool { ["thermal", "battery-low", "closed-limit"].contains(phase) }
    /// Older services ignore the conditions file.
    var canChoose: Bool { running && !needsServiceUpdate && !serviceVersionUnknown }
    /// The user's choice asks for a hold on this supply. An unknown supply
    /// doesn't end one, nor does a power cut that may be over in a moment.
    var wanted: Bool {
        choice.manual || (choice.onPower && !powerMuted && (power != "battery" || graceSeconds != nil))
    }
    /// Whether the service would hold with these choices.
    var keepsAwake: Bool {
        if discharging, let battery, battery < choice.floor { return false }
        if lidClosed == true, power == "battery", choice.closedHours > 0, closedMinutes >= choice.closedHours * 60 {
            return false
        }
        return wanted && !(sleepsAtOnce && !choice.awakeClosed)
    }
    /// What to expect once the service has this choice. `now` also counts if
    /// it changes no setting: off lasts until power is connected again, on
    /// ends that.
    func after(_ new: Choice, now: [String] = []) -> DaemonStatus {
        let off = now == ["--for", "off"]
        let same = new.manual == choice.manual && new.onPower == choice.onPower
        var s = self
        s.choice = new
        s.powerMuted = (off || (same && now.isEmpty && powerMuted)) && new.onPower && power != "battery"
        // The wait after a power cut goes on, unless the user changes what counts.
        let left = graceSeconds.map { $0 + new.powerWait - choice.powerWait }
        s.graceSeconds = same && !off ? left.flatMap { $0 > 0 ? $0 : nil } : nil
        return s
    }
    /// macOS itself warns. On battery a closed Mac pauses one level sooner.
    var overheated: Bool { (thermalPressure ?? 0) >= 3 }
    /// The battery temperature at which a closed Mac pauses on this supply.
    var heatLimit: Int { choice.heat - (power == "battery" ? Choice.sooner : 0) }
    /// Letting go now puts the Mac to sleep before anyone opens the lid.
    var sleepsAtOnce: Bool { lidClosed == true && clamshellSleeps != false }
    func secondsLeft(at now: Date = Date()) -> Int? {
        guard let until = choice.until, until > now else { return nil }
        // A second that has started still counts.
        return Int(until.timeIntervalSince(now).rounded(.up))
    }
    var externalHold: Bool { running && sleepDisabled == true && pendingSleepDisabled == nil && owned == false }

    // First release with the current service. The signing preflight verifies
    // that the service sources and dependencies still match this release.
    static let minimumServiceVersion = "0.10.1"

    private var olderService: Bool? {
        version.flatMap { LidwardVersion.isOlder($0, than: Self.minimumServiceVersion) }
    }
    var needsServiceUpdate: Bool { running && olderService == true }
    var serviceVersionUnknown: Bool { running && olderService == nil }

    /// Turns off an older service that keeps the Mac awake. Only the command
    /// installed with it writes what it reads. 0.8 was the first release.
    var olderOff: [String]? {
        guard needsServiceUpdate, holding, let version, LidwardVersion.isOlder(version, than: "0.8.0") == false
        else { return nil }
        if LidwardVersion.isOlder(version, than: "0.9.0") == false { return ["--for", "off"] }
        // On battery only a time keeps "auto" on. Choosing it again ends that.
        return ["--mode", mode == "auto" && power == "battery" ? "auto" : "off"]
    }
}
