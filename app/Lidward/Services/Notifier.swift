import AppKit
import UserNotifications

/// Tells the user why keeping awake paused. They may only see it later, when
/// they open the lid.
enum Notifier {
    private static let id = "paused"
    private static var center: UNUserNotificationCenter { .current() }

    /// macOS asks the user once and remembers the answer.
    static func request(_ done: @escaping @MainActor (Bool) -> Void) {
        center.requestAuthorization(options: [.alert]) { granted, _ in
            Task { @MainActor in done(granted) }
        }
    }

    static func allowed(_ done: @escaping @MainActor (Bool) -> Void) {
        center.getNotificationSettings { settings in
            let allowed = settings.authorizationStatus != .denied
            Task { @MainActor in done(allowed) }
        }
    }

    static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    static func paused(_ pause: (title: String, note: String)) {
        let note = UNMutableNotificationContent()
        note.title = pause.title
        note.body = pause.note
        // One notice at a time: a newer pause replaces the older one.
        center.add(UNNotificationRequest(identifier: id, content: note, trigger: nil))
    }

    static func clear() { center.removeDeliveredNotifications(withIdentifiers: [id]) }
}
