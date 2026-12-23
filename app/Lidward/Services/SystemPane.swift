import AppKit

/// A page of System Settings where macOS has the last word.
enum SystemPane {
    case lock, notices, logout

    private var id: String {
        switch self {
        case .lock: "com.apple.Lock-Screen-Settings.extension"
        case .notices: "com.apple.Notifications-Settings.extension"
        case .logout: "com.apple.settings.PrivacySecurity.extension"
        }
    }

    func open() { URL(string: "x-apple.systempreferences:\(id)").map { _ = NSWorkspace.shared.open($0) } }
}
