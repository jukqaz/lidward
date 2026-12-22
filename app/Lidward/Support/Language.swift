import Foundation

/// Follows the Mac's language, or the one chosen for Lidward in System
/// Settings. Korean reads Korean; every other language reads English.
enum Language {
    static var korean = Bundle.main.preferredLocalizations.first?.hasPrefix("ko") == true
}

/// Both texts sit side by side, so neither language can be left out.
func tr(_ korean: String, _ english: String) -> String { Language.korean ? korean : english }
