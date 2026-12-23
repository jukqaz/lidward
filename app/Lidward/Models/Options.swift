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

/// What the app itself does, apart from the service. Nothing is on until chosen.
struct Options: Equatable {
    var updates = UpdateMode.notify
    /// Show the time left next to the icon.
    var countdown = false

    var notifyPause = false
    var notifyEnd = false
    var notifyChange = false

    /// Minutes without input before the open screen dims; 0 is never.
    var idleMinutes = 0
    /// How far it dims, in percent.
    var idleFloor = 20

    /// Turn Wi-Fi off and on after this many minutes without a connection.
    var wifi = false
    var wifiAfter = 3
    var wifiAgain = 10
    var wifiClosedOnly = true

    var triggers = Trigger.presets

    /// For how long it turns on, in minutes; 0 has no end.
    static let times = [15, 30, 60, 120, 240, 480, 720, 0]
    static let delays = [1, 5, 10, 15, 30]
    static let idleFloors = 0...50
    static let wifiAfters = [1, 3, 5, 10]
    static let wifiAgains = [5, 10, 30, 60]

    /// The service can’t see these triggers, so the app checks them for it.
    var watches: Bool { triggers.contains(where: \.active) }
    var notifies: Bool { notifyPause || notifyEnd || notifyChange }
}
