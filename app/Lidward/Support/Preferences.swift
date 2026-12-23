import Foundation

/// The app's saved settings. Only what the user changed is stored, so an
/// untouched setting follows the defaults of a newer version.
struct Preferences {
    private let store: UserDefaults

    init(_ store: UserDefaults = .standard) { self.store = store }

    private static let flags: [(String, WritableKeyPath<Options, Bool>)] = [
        ("menuBarCountdown", \.countdown), ("alertPaused", \.alerts.paused),
    ]
    private static let numbers: [(String, WritableKeyPath<Options, Int>, [Int])] = [
        ("idleDimMinutes", \.idleMinutes, [0] + Options.delays),
        ("idleDimFloor", \.idleFloor, Array(Options.idleFloors)),
        ("reconnectMinutes", \.wifiMinutes, [0] + Options.wifiDelays),
        ("alertEnding", \.alerts.ending, [0] + Alerts.endings), ("alertLong", \.alerts.long, [0] + Alerts.longs),
        ("alertHeat", \.alerts.heat, [0] + Alerts.heats),
    ]

    var options: Options {
        get {
            var o = Options()
            for (key, path) in Self.flags {
                if let value = store.object(forKey: key) as? Bool { o[keyPath: path] = value }
            }
            for (key, path, allowed) in Self.numbers {
                if let value = store.object(forKey: key) as? Int, allowed.contains(value) { o[keyPath: path] = value }
            }
            if let mode = store.string(forKey: "updates").flatMap(UpdateMode.init) { o.updates = mode }
            if let ending = store.string(forKey: "ending").flatMap(Ending.init) { o.ending = ending }
            return o
        }
        nonmutating set {
            let old = options
            for (key, path) in Self.flags where newValue[keyPath: path] != old[keyPath: path] {
                store.set(newValue[keyPath: path], forKey: key)
            }
            for (key, path, _) in Self.numbers where newValue[keyPath: path] != old[keyPath: path] {
                store.set(newValue[keyPath: path], forKey: key)
            }
            if newValue.updates != old.updates { store.set(newValue.updates.rawValue, forKey: "updates") }
            if newValue.ending != old.ending { store.set(newValue.ending.rawValue, forKey: "ending") }
        }
    }

    /// Carries over what an earlier version saved, once.
    func upgrade(used: Bool) {
        keepEarlierDefaults(used: used)
        // 0.9 had one level for all notices, and one delay for Wi-Fi.
        if let level = store.object(forKey: "notices") as? String, level != "never" {
            options.alerts = Alerts(paused: true, ending: 5, long: 8, heat: 5)
        }
        if store.object(forKey: "reconnectWiFi") as? Bool == true { options.wifiMinutes = 3 }
        for key in ["notices", "reconnectWiFi"] { store.removeObject(forKey: key) }
    }

    /// Before 0.9 some settings were on without being asked. Someone who used
    /// Lidward then keeps them; a new user starts with nothing on.
    private func keepEarlierDefaults(used: Bool) {
        guard !store.bool(forKey: "asksFirst") else { return }
        store.set(true, forKey: "asksFirst")
        let automatic = store.object(forKey: "automaticUpdates") as? Bool
        let notices = store.object(forKey: "notifyEvents") as? Bool
        for key in ["automaticUpdates", "notifyEvents"] { store.removeObject(forKey: key) }
        guard used || automatic != nil else { return }
        store.set((automatic == false ? UpdateMode.never : .install).rawValue, forKey: "updates")
        if notices != false { store.set("important", forKey: "notices") }
        if store.object(forKey: "menuBarCountdown") == nil { store.set(true, forKey: "menuBarCountdown") }
    }

    /// When Lidward turned Wi-Fi off, until it is on again.
    var wifiOffAt: Date? {
        get { store.object(forKey: "wifiOffAt") as? Date }
        nonmutating set { store.set(newValue, forKey: "wifiOffAt") }
    }

    /// The time picked last; 0 has no end.
    var lastTime: Int {
        get { (store.object(forKey: "timerMinutes") as? Int).flatMap { Options.times.contains($0) ? $0 : nil } ?? 0 }
        nonmutating set { store.set(newValue, forKey: "timerMinutes") }
    }

    /// Set by the user or an administrator in System Settings; 0 is never.
    var logoutMinutes: Int { max(0, store.integer(forKey: "com.apple.autologout.AutoLogOutDelay")) / 60 }
}
