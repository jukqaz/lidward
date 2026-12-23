import AppKit
import UserNotifications

/// Shows the notices. The user may only see them later, when they open the lid.
enum Notifier {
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

    static func show(_ notice: Notice) {
        let note = UNMutableNotificationContent()
        note.title = notice.title
        note.body = notice.body
        center.add(UNNotificationRequest(identifier: notice.kind.rawValue, content: note, trigger: nil))
    }

    static func clear() {
        center.removeDeliveredNotifications(withIdentifiers: Notice.Kind.allCases.map(\.rawValue))
    }
}
