/// The lasting choice. Only the user changes it.
enum KeepMode: String, CaseIterable {
    case off, auto, on

    var title: String {
        switch self {
        case .off: tr("끄기", "Off")
        case .auto: tr("자동", "Auto")
        case .on: tr("계속 켜기", "Always On")
        }
    }
    /// Read after “then”, when a timer ends.
    var next: String { self == .off ? tr("꺼짐", "off") : title }
    var help: String {
        switch self {
        case .off: tr("평소처럼 절전합니다.", "Sleeps as usual.")
        case .auto: tr("전원을 연결한 동안 켜집니다.", "On while plugged in.")
        case .on: tr("배터리에서도 켜집니다.", "On, even on battery.")
        }
    }
}
