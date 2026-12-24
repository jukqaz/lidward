import AppKit
import UserNotifications

/// Shows the notices. The user may only see them later, when they open the lid.
enum Notifier {
    private static var center: UNUserNotificationCenter { .current() }
    private static let front = Front()

    /// Without this, macOS shows nothing while a Lidward window is in front.
    private final class Front: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(
            _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
            withCompletionHandler show: @escaping (UNNotificationPresentationOptions) -> Void
        ) { show([.banner, .list]) }
    }

    static func start() { center.delegate = front }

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

    static func show(_ notice: Notice) {
        let note = UNMutableNotificationContent()
        note.title = notice.title
        note.body = notice.body
        center.add(UNNotificationRequest(identifier: notice.kind.rawValue, content: note, trigger: nil)) { error in
            let kind = notice.kind.rawValue
            AppLog.note(
                "notice", error.map { "\(kind): \($0.localizedDescription)" } ?? kind, error == nil ? .info : .warn)
        }
    }

    static func clear() {
        center.removeDeliveredNotifications(withIdentifiers: Notice.Kind.allCases.map(\.rawValue))
    }
}
