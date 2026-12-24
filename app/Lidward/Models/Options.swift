import Foundation

enum UpdateMode: String, CaseIterable {
    case never, notify, install

    var title: String {
        switch self {
        case .never: tr("확인 안 함", "Don’t Check")
        case .notify: tr("알리기만", "Tell Me")
        case .install: tr("자동 설치", "Install Automatically")
        }
    }
}

/// What the user wants to hear about.
struct Alerts: Equatable {
    /// It paused by itself.
    var paused = false
    /// So many minutes before the chosen time is over; 0 is never.
    var ending = 0
    /// A closed Mac is so many degrees below the stop; 0 is never.
    var heat = 0

    var isOn: Bool { self != Alerts() }

    static let endings = [1, 5, 10]
    static let heats = [3, 5, 10]
}

/// What follows once the chosen time is over and nothing else keeps it on.
enum Ending: String, CaseIterable {
    case nothing, screen, sleep

    var title: String {
        switch self {
        case .nothing: tr("절전 방지만 끄기", "Only Turn Off Keep Awake")
        case .screen: tr("화면 끄기", "Turn Off the Screen")
        case .sleep: tr("절전하기", "Sleep")
        }
    }
}

/// What the app itself does, apart from the service. Nothing is on until chosen.
struct Options: Equatable {
    var updates = UpdateMode.notify
    /// Show the time left in the menu bar, in the place of the light.
    var countdown = false
    var alerts = Alerts()
    var ending = Ending.nothing

    /// Minutes without input before the open screen dims; 0 is never.
    var idleMinutes = 0
    /// How far it dims, in percent.
    var idleFloor = 20

    /// Reconnect Wi-Fi that a closed Mac lost for so many minutes; 0 is never.
    var wifiMinutes = 0

    /// For how long it turns on, in minutes. No limit is apart from these.
    static let times = [30, 60, 120, 300]
    /// Up to 0.10. One of these stays until another time is picked.
    static let earlierTimes = [15, 240, 480, 720]
    static let delays = [1, 5, 10, 15, 30]
    static let idleFloors = 0...50
    static let wifiDelays = [1, 3, 5, 10]
}
