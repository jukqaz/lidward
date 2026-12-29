import Foundation

enum Language {
    static var korean = Bundle.main.preferredLocalizations.first?.hasPrefix("ko") == true
}

func tr(_ english: String, _ korean: String) -> String { Language.korean ? korean : english }

enum Words {
    static var cancel: String { tr("Cancel", "취소") }
    static var checking: String { tr("Checking", "확인 중") }
    static var installing: String { tr("Installing", "설치 중") }
    static var checkForUpdates: String { tr("Check for Updates", "업데이트 확인") }
    static var systemSettings: String { tr("Open System Settings", "시스템 설정 열기") }
}
