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

enum NoticeLevel: String, CaseIterable {
    case never, important, all

    var title: String {
        switch self {
        case .never: tr("안 함", "Never")
        case .important: tr("중요한 것만", "Only Important")
        case .all: tr("모두", "All")
        }
    }
}

/// What follows once the chosen time is over and nothing else keeps it on.
enum Ending: String, CaseIterable {
    case nothing, screen, sleep

    var title: String {
        switch self {
        case .nothing: tr("그대로 두기", "Do Nothing")
        case .screen: tr("화면 끄기", "Turn Off the Screen")
        case .sleep: tr("절전하기", "Sleep")
        }
    }
}

/// What the app itself does, apart from the service. Nothing is on until chosen.
struct Options: Equatable {
    var updates = UpdateMode.notify
    /// Show next to the icon for how long it stays on.
    var countdown = false
    var notices = NoticeLevel.never
    var ending = Ending.nothing

    /// Minutes without input before the open screen dims; 0 is never.
    var idleMinutes = 0
    /// How far it dims, in percent.
    var idleFloor = 20

    /// Reconnect Wi-Fi that a closed Mac lost.
    var wifi = false

    /// For how long it turns on, in minutes; 0 has no end.
    static let times = [15, 30, 60, 120, 240, 480, 720, 0]
    static let delays = [1, 5, 10, 15, 30]
    static let idleFloors = 0...50
}
