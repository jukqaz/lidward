import Foundation

struct Preferences {
    private let store: UserDefaults

    init(_ store: UserDefaults = .standard) { self.store = store }

    private static let flags: [(String, WritableKeyPath<Options, Bool>)] = [
        ("menuBarCountdown", \.countdown), ("sounds", \.sounds), ("alertPaused", \.alerts.paused),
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

    func removeLeftovers() {
        for key in [
            "asksFirst", "notices", "reconnectWiFi", "automaticUpdates", "notifyEvents", "dimOnLidClose", "settingsTab",
            "NSWindow Frame com_apple_SwiftUI_Settings_window",
        ] { store.removeObject(forKey: key) }
    }

    var wifiOffAt: Date? {
        get { store.object(forKey: "wifiOffAt") as? Date }
        nonmutating set { store.set(newValue, forKey: "wifiOffAt") }
    }

    var shareID: String? {
        get { store.string(forKey: "shareID") }
        nonmutating set { store.set(newValue, forKey: "shareID") }
    }

    var forgetting: [String] {
        get { store.stringArray(forKey: "forgetting") ?? [] }
        nonmutating set { store.set(newValue.isEmpty ? nil : newValue, forKey: "forgetting") }
    }

    var sharedAt: Date? {
        get { store.object(forKey: "sharedAt") as? Date }
        nonmutating set { store.set(newValue, forKey: "sharedAt") }
    }

    var sharedUntil: Date? {
        get { store.object(forKey: "sharedUntil") as? Date }
        nonmutating set { store.set(newValue, forKey: "sharedUntil") }
    }

    var crashesUntil: Date? {
        get { store.object(forKey: "crashesUntil") as? Date }
        nonmutating set { store.set(newValue, forKey: "crashesUntil") }
    }

    var lastTime: Int {
        get {
            (store.object(forKey: "timerMinutes") as? Int).flatMap {
                (Options.times + Options.earlierTimes).contains($0) ? $0 : nil
            } ?? 0
        }
        nonmutating set { store.set(newValue, forKey: "timerMinutes") }
    }
}
