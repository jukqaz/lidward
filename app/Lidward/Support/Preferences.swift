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
        ("alertEnding", \.alerts.ending, [0] + Alerts.endings), ("alertHeat", \.alerts.heat, [0] + Alerts.heats),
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

    /// Carries over what an earlier version saved, once. 0.9 had one level for
    /// all notices, and one delay for Wi-Fi. Before 0.9 some settings were on
    /// without being asked, and someone who used it then keeps them. The service
    /// tells, because it is updated after the app.
    func upgrade(service: String? = nil) {
        let automatic = store.object(forKey: "automaticUpdates") as? Bool
        let early = service.map { LidwardVersion.isOlder($0, than: "0.9.0") == true } ?? (automatic != nil)
        // 0.9 set this, too.
        let asked = store.bool(forKey: "asksFirst")
        // A silent service may say at the next start that this was 0.8.
        guard service != nil || early || asked else { return }
        let alerts = Alerts(paused: true, ending: 5, heat: 5)
        if let level = store.object(forKey: "notices") as? String, level != "never" { options.alerts = alerts }
        if store.object(forKey: "reconnectWiFi") as? Bool == true { options.wifiMinutes = 3 }
        if early, !asked {
            if store.object(forKey: "updates") == nil { options.updates = automatic == false ? .never : .install }
            let chosen = ["alertPaused", "alertEnding", "alertHeat"].contains { store.object(forKey: $0) != nil }
            if store.object(forKey: "notifyEvents") as? Bool != false, !chosen { options.alerts = alerts }
            if store.object(forKey: "menuBarCountdown") == nil { options.countdown = true }
        }
        store.set(true, forKey: "asksFirst")
        for key in ["notices", "reconnectWiFi", "automaticUpdates", "notifyEvents"] { store.removeObject(forKey: key) }
    }

    /// When Lidward turned Wi-Fi off, until it is on again.
    var wifiOffAt: Date? {
        get { store.object(forKey: "wifiOffAt") as? Date }
        nonmutating set { store.set(newValue, forKey: "wifiOffAt") }
    }

    /// The time picked last, in minutes; 0 has no end.
    var lastTime: Int {
        get {
            (store.object(forKey: "timerMinutes") as? Int).flatMap {
                (Options.times + Options.earlierTimes).contains($0) ? $0 : nil
            } ?? 0
        }
        nonmutating set { store.set(newValue, forKey: "timerMinutes") }
    }
}
