import AppKit
import os

/// Every question and notice that needs its own window: what happened, then
/// what to do.
enum Dialogs {
    private static let logger = Logger(subsystem: "io.github.jukqaz.lidward.app", category: "operations")

    static func make(_ title: String, _ text: String, _ buttons: String...) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.window.appearance = .lidward
        for button in buttons { alert.addButton(withTitle: button) }
        return alert
    }

    private static func run(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }

    /// `log` goes to the private system log, never on screen.
    static func tell(_ title: String, _ text: String, log: String? = nil) {
        if let log { logger.error("\(title, privacy: .public): \(log, privacy: .private)") }
        _ = run(make(title, text))
    }

    // MARK: Questions

    enum Leaving { case keep, turnOff, stay }

    /// The service goes on without the app, which nobody would notice later.
    static func leaving(_ status: DaemonStatus) -> NSAlert {
        var text = [tr("화면 밝기 조절, 알림, Wi-Fi 다시 연결은 멈춥니다.", "Dimming, notifications and reconnecting Wi-Fi stop.")]
        if status.sleepsAtOnce {
            text.append(
                tr(
                    "덮개가 닫혀 있어 끄면 바로 절전되고 원격 연결도 끊깁니다.",
                    "The lid is closed, so turning off sleeps right away and ends any remote session."))
        }
        let alert = make(
            tr("종료해도 절전 방지는 켜져 있습니다", "Your Mac stays awake after you quit"), text.joined(separator: "\n"),
            tr("켠 채로 종료", "Quit and Keep On"), tr("끄고 종료", "Turn Off and Quit"), Words.cancel)
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        return alert
    }

    static func askLeaving(_ status: DaemonStatus) -> Leaving {
        switch run(leaving(status)) {
        case .alertFirstButtonReturn: .keep
        case .alertSecondButtonReturn: .turnOff
        default: .stay
        }
    }

    /// A choice that lets a closed Mac sleep at once.
    static func sleeping() -> NSAlert {
        let alert = make(
            tr("절전 방지가 꺼지고 바로 절전됩니다", "Your Mac will sleep right away"),
            tr("덮개가 닫혀 있습니다. 원격 연결도 끊깁니다.", "The lid is closed. Any remote session ends too."),
            Words.cancel, tr("끄고 절전", "Turn Off and Sleep"))
        alert.buttons.last?.hasDestructiveAction = true
        return alert
    }

    static func confirmSleep() -> Bool { run(sleeping()) == .alertSecondButtonReturn }

    /// macOS has the last word on login items and notifications.
    static func allowInSettings(_ title: String, _ text: String, open: () -> Void) {
        let alert = make(title, text, Words.systemSettings, Words.cancel)
        if run(alert) == .alertFirstButtonReturn { open() }
    }

    // MARK: Failures

    static func notSaved(_ log: String) {
        tell(
            tr("바꾸지 못했습니다", "Couldn’t change it"),
            tr("관리자 계정으로 다시 시도하세요.", "Try again from an administrator account."), log: log)
    }

    static func notInstalled(_ log: String) {
        tell(
            tr("설치하지 못했습니다", "Couldn’t install"),
            tr("전원을 연결하고 다시 시도하세요.", "Connect power and try again."), log: log)
    }

    static func stillChecking() {
        tell(tr("아직 확인 중입니다", "Still checking"), tr("잠시 후 다시 확인하세요.", "Look again in a moment."))
    }
}
