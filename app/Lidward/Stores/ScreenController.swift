import AppKit

/// Dims the built-in screen for this login session and gives it back when the
/// session, the app or the hold ends.
final class ScreenController {
    /// kCGAnyInputEventType. Imported C enums accept any raw value, so the
    /// fallback is never used.
    private static let anyInput = CGEventType(rawValue: ~0) ?? .null

    private let brightness = Brightness()
    private lazy var session = BrightnessSession(panel: brightness) { message in
        AppLog.note("brightness", message, message.contains("unconfirmed") ? .warn : .info)
    }
    /// This login session is on the physical display. Fast user switching
    /// posts a notification, so it isn't asked every second.
    private(set) var onConsole = ScreenController.sessionOnConsole()
    /// The service sees only what macOS makes of them.
    private(set) var externalDisplays = ScreenController.countExternal()
    private(set) var wakes = 0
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
        // What macOS itself did, to compare with what was asked for.
        for (name, text) in [
            (NSWorkspace.screensDidSleepNotification, "the displays turned off"),
            (NSWorkspace.screensDidWakeNotification, "the displays turned on"),
            (NSWorkspace.willSleepNotification, "the Mac goes to sleep"),
            (NSWorkspace.didWakeNotification, "the Mac woke up"),
            (NSWorkspace.sessionDidResignActiveNotification, "another user is at the Mac"),
            (NSWorkspace.sessionDidBecomeActiveNotification, "this user is at the Mac again"),
        ] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in AppLog.note("mac", text) }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.wakes += 1
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.noteDisplays() }
    }

    private static var displays: [CGDirectDisplayID] {
        NSScreen.screens.compactMap {
            $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        }
    }

    private static func countExternal() -> Int { displays.count { CGDisplayIsBuiltin($0) == 0 } }

    /// The brightness and the displays as they are, for the log.
    var seen: [String: Any] {
        [
            "brightness": brightness.read().map { Int(($0 * 100).rounded()) } as Any? ?? "unknown",
            "idle_s": Int(Self.idle()),
            "displays": Self.displays.map { id in
                [
                    CGDisplayIsBuiltin(id) == 0 ? "external" : "built-in",
                    "\(CGDisplayPixelsWide(id))x\(CGDisplayPixelsHigh(id))", CGDisplayIsAsleep(id) == 0 ? "on" : "off",
                ].joined(separator: " ")
            },
        ]
    }

    private func noteDisplays() {
        let (before, now) = (externalDisplays, Self.countExternal())
        guard now != before else { return }
        externalDisplays = now
        AppLog.note("displays", "external displays \(before) -> \(now)", .info, ["external": now])
    }

    private static func sessionOnConsole() -> Bool {
        let d = CGSessionCopyCurrentDictionary() as? [String: Any]
        return d?[kCGSessionOnConsoleKey] as? Bool == true
    }

    func inherit(_ pending: BrightnessSession.Saved, status: DaemonStatus) {
        if onConsole { session.inherit(pending, status: status) }
    }

    func canHandOff(lidClosed: Bool?) -> Bool { session.canHandOff(lidClosed: lidClosed) }

    /// Whether the panel's state changed.
    func tick(_ status: DaemonStatus, _ options: Options, replacingService: Bool) -> Bool {
        guard onConsole, brightness.supported || session.ownsPanel else { return false }
        let previous = session.state
        session.tick(
            status: status, idleMinutes: options.idleMinutes, idleFloor: Float(options.idleFloor) / 100,
            replacingService: replacingService, sessionIdle: Self.idle)
        return previous != session.state
    }

    func restore(reason: String) {
        if onConsole { session.restore(reason: reason, sessionIdle: Self.idle) }
    }

    static func idle() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}
