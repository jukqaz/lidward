import Foundation

enum UpdateMode: String, CaseIterable {
    case never, notify, install

    var title: String {
        switch self {
        case .never: tr("Don’t Check", "확인 안 함")
        case .notify: tr("Tell Me", "알리기만")
        case .install: tr("Install Automatically", "자동 설치")
        }
    }
}

struct Alerts: Equatable {
    var paused = false
    var ending = 0
    var heat = 0

    var isOn: Bool { self != Alerts() }

    static let endings = [1, 5, 10]
    static let heats = [3, 5, 10]
}

enum Ending: String, CaseIterable {
    case nothing, screen, sleep

    var title: String {
        switch self {
        case .nothing: tr("Only Turn Off Keep Awake", "절전 방지만 끄기")
        case .screen: tr("Turn Off the Screen", "화면 끄기")
        case .sleep: tr("Sleep", "절전하기")
        }
    }
}

struct Options: Equatable {
    var updates = UpdateMode.notify
    var countdown = false
    var sounds = false
    var alerts = Alerts()
    var ending = Ending.nothing

    var idleMinutes = 0
    var idleFloor = 20

    var wifiMinutes = 0

    static let times = [30, 60, 120, 300]
    static let earlierTimes = [15, 240, 480, 720]
    static let delays = [1, 5, 10, 15, 30]
    static let idleFloors = 0...50
    static let wifiDelays = [1, 3, 5, 10]
}
