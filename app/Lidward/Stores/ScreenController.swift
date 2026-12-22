import AppKit
import os

/// Dims the built-in screen for this login session and gives it back when the
/// session, the app or the hold ends.
final class ScreenController {
    private static let logger = Logger(subsystem: "io.github.jukqaz.lidward.app", category: "brightness")
    /// kCGAnyInputEventType. Imported C enums accept any raw value, so the
    /// fallback is never used.
    private static let anyInput = CGEventType(rawValue: ~0) ?? .null

    private let brightness = Brightness()
    private lazy var session = BrightnessSession(panel: brightness) { message in
        Self.logger.notice("\(message, privacy: .public)")
    }
    /// This login session is on the physical display. Fast user switching
    /// posts a notification, so it isn't asked every second.
    private(set) var onConsole = ScreenController.sessionOnConsole()
    /// The session came back to the physical display.
    var returned: () -> Void = {}

    var state: BrightnessSession.State { session.state }
    var ownsPanel: Bool { session.ownsPanel }
    var available: Bool { session.ownsPanel || brightness.available }

    init() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) {
            [weak self] _ in
            self?.onConsole = true
            self?.returned()
        }
        center.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) {
            [weak self] _ in
            // Hand the panel back before the next user's session owns it.
            self?.restore(reason: "switched to another user")
            self?.onConsole = false
        }
    }

    static func sessionOnConsole() -> Bool {
        let d = CGSessionCopyCurrentDictionary() as? [String: Any]
        return d?[kCGSessionOnConsoleKey] as? Bool == true
    }

    func inherit(_ pending: BrightnessSession.Saved, status: DaemonStatus) {
        if onConsole { session.inherit(pending, status: status) }
    }

    func canHandOff(lidClosed: Bool?) -> Bool { session.canHandOff(lidClosed: lidClosed) }

    /// Whether the panel's state changed.
    func tick(_ status: DaemonStatus, _ preferences: Preferences, replacingService: Bool) -> Bool {
        guard onConsole, brightness.supported || session.ownsPanel else { return false }
        let previous = session.state
        session.tick(
            status: status, idleMinutes: preferences.idleMinutes, idleFloor: Float(preferences.idleFloor) / 100,
            replacingService: replacingService, sessionIdle: Self.idle)
        return previous != session.state
    }

    func restore(reason: String) {
        if onConsole { session.restore(reason: reason, sessionIdle: Self.idle) }
    }

    private static func idle() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}
