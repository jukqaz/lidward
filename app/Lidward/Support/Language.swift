import Foundation

/// Follows the Mac's language, or the one chosen for Lidward in System
/// Settings. Korean reads Korean; every other language reads English.
enum Language {
    static var korean = Bundle.main.preferredLocalizations.first?.hasPrefix("ko") == true
}

/// Both texts sit side by side, so neither language can be left out.
func tr(_ korean: String, _ english: String) -> String { Language.korean ? korean : english }

/// What more than one place says.
enum Words {
    static var cancel: String { tr("취소", "Cancel") }
    static var checking: String { tr("확인 중", "Checking") }
    static var checkForUpdates: String { tr("업데이트 확인", "Check for Updates") }
    /// Apart from Lidward's own settings.
    static var systemSettings: String { tr("시스템 설정 열기", "Open System Settings") }
}
