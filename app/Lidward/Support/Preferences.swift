import Foundation

/// The app's saved settings. Only what the user changed is stored, so an
/// untouched setting follows the defaults of a newer version.
struct Preferences {
    private let store: UserDefaults

    init(_ store: UserDefaults = .standard) { self.store = store }

    /// Minutes without input before the open screen dims; 0 is never.
    var idleMinutes: Int {
        get {
            let minutes = store.object(forKey: "idleDimMinutes") as? Int ?? 0
            // 30 minutes could be chosen before 0.6.
            return MenuSnapshot.delays.contains(minutes) || minutes == 30 ? minutes : 0
        }
        nonmutating set { store.set(newValue, forKey: "idleDimMinutes") }
    }

    /// How far an idle screen dims, in percent.
    var idleFloor: Int {
        get {
            let percent = store.object(forKey: "idleDimFloor") as? Int ?? 20
            return MenuSnapshot.idleFloors.contains(percent) ? percent : 20
        }
        nonmutating set { store.set(newValue, forKey: "idleDimFloor") }
    }

    /// Reconnect Wi-Fi while closed.
    var keepsWiFi: Bool {
        get { store.bool(forKey: "reconnectWiFi") }
        nonmutating set { store.set(newValue, forKey: "reconnectWiFi") }
    }

    /// Lidward turned Wi-Fi off and still has to turn it on.
    var wifiIsOff: Bool {
        get { store.bool(forKey: "wifiTurnedOff") }
        nonmutating set { store.set(newValue ? true : nil, forKey: "wifiTurnedOff") }
    }

    var notifies: Bool {
        get { store.object(forKey: "notifyEvents") as? Bool ?? true }
        nonmutating set { store.set(newValue, forKey: "notifyEvents") }
    }

    var showsCountdown: Bool {
        get { store.object(forKey: "menuBarCountdown") as? Bool ?? true }
        nonmutating set { store.set(newValue, forKey: "menuBarCountdown") }
    }

    /// The timer button pressed last, to highlight it while the timer runs.
    var timerMinutes: Int? {
        get { store.object(forKey: "timerMinutes") as? Int }
        nonmutating set { store.set(newValue, forKey: "timerMinutes") }
    }
}
