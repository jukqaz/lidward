import AppKit

/// Turning the screen off locks the Mac only if macOS asks for the password
/// at once.
enum ScreenLock {
    /// `nil` if macOS doesn't tell.
    static func immediate(
        _ answer: String = LidwardCLI.exec("/usr/sbin/sysadminctl", ["-screenLock", "status"], timeout: 5).output
    ) -> Bool? {
        guard let state = answer.range(of: "screenLock ").map({ answer[$0.upperBound...] }) else { return nil }
        if state.hasPrefix("delay is immediate") { return true }
        return state.hasPrefix("is off") || state.hasPrefix("delay is ") ? false : nil
    }

    static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
