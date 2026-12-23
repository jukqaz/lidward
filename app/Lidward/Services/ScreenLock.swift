import AppKit

/// Turning the screen off locks the Mac only if macOS asks for the password
/// at once.
enum ScreenLock {
    enum Answer { case atOnce, later, unknown }

    static func read(
        _ answer: String = LidwardCLI.exec("/usr/sbin/sysadminctl", ["-screenLock", "status"], timeout: 5).output
    ) -> Answer {
        guard let state = answer.range(of: "screenLock ").map({ answer[$0.upperBound...] }) else { return .unknown }
        if state.hasPrefix("delay is immediate") { return .atOnce }
        return state.hasPrefix("is off") || state.hasPrefix("delay is ") ? .later : .unknown
    }

    static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
