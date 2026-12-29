import Foundation

enum Language {
    static var korean = Bundle.main.preferredLocalizations.first?.hasPrefix("ko") == true
}

func tr(_ korean: String, _ english: String) -> String { Language.korean ? korean : english }

enum Words {
    static var cancel: String { tr("취소", "Cancel") }
    static var checking: String { tr("확인 중", "Checking") }
    static var installing: String { tr("설치 중", "Installing") }
    static var checkForUpdates: String { tr("업데이트 확인", "Check for Updates") }
    static var systemSettings: String { tr("시스템 설정 열기", "Open System Settings") }
}
