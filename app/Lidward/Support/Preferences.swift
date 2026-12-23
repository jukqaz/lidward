import Foundation

/// The app's saved settings. Only what the user changed is stored, so an
/// untouched setting follows the defaults of a newer version.
struct Preferences {
    private let store: UserDefaults

    init(_ store: UserDefaults = .standard) { self.store = store }

    private static let flags: [(String, WritableKeyPath<Options, Bool>)] = [
        ("menuBarCountdown", \.countdown), ("notifyEvents", \.notifyPause), ("notifyEnd", \.notifyEnd),
        ("notifyChange", \.notifyChange), ("reconnectWiFi", \.wifi), ("wifiClosedOnly", \.wifiClosedOnly),
    ]
    private static let numbers: [(String, WritableKeyPath<Options, Int>, [Int])] = [
        ("idleDimMinutes", \.idleMinutes, [0] + Options.delays),
        ("idleDimFloor", \.idleFloor, Array(Options.idleFloors)),
        ("wifiAfter", \.wifiAfter, Options.wifiAfters), ("wifiAgain", \.wifiAgain, Options.wifiAgains),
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
            if let data = store.data(forKey: "triggers"),
                let triggers = try? JSONDecoder().decode([Trigger].self, from: data)
            {
                o.triggers = Self.checked(triggers)
            }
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
            if newValue.triggers != old.triggers {
                store.set(try? JSONEncoder().encode(newValue.triggers), forKey: "triggers")
            }
        }
    }

    /// Before 0.9 some settings were on without being asked. Someone who used
    /// Lidward then keeps them; a new user starts with nothing on.
    func keepEarlierDefaults(used: Bool) {
        guard !store.bool(forKey: "asksFirst") else { return }
        store.set(true, forKey: "asksFirst")
        let automatic = store.object(forKey: "automaticUpdates") as? Bool
        store.removeObject(forKey: "automaticUpdates")
        guard used || automatic != nil else { return }
        store.set((automatic == false ? UpdateMode.never : .install).rawValue, forKey: "updates")
        for key in ["notifyEvents", "menuBarCountdown"] where store.object(forKey: key) == nil {
            store.set(true, forKey: key)
        }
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

    /// See `TriggerWatcher`. Kept for an update of the app in between.
    var muted: Set<String> {
        get { Set(store.stringArray(forKey: "mutedTriggers") ?? []) }
        nonmutating set { store.set(newValue.isEmpty ? nil : newValue.sorted(), forKey: "mutedTriggers") }
    }

    /// The last time it was turned off that `TriggerWatcher` knows about.
    var offAt: Int? {
        get { store.object(forKey: "offAt") as? Int }
        nonmutating set { store.set(newValue, forKey: "offAt") }
    }

    private static func checked(_ triggers: [Trigger]) -> [Trigger] {
        var ids: Set<String> = []
        return triggers.filter { ids.insert($0.id).inserted }.prefix(Trigger.most).map {
            var t = $0
            t.name = String(t.name.prefix(Trigger.longestName))
            t.apps = Array(t.apps.prefix(Trigger.mostApps))
            if let h = t.hours, !h.valid { (t.on, t.hours) = (false, .init()) }
            return t
        }
    }
}
