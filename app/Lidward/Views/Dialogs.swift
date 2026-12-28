import AppKit

/// Every question and notice that needs its own window: what happened, then
/// what to do.
enum Dialogs {
    private static func make(_ title: String, _ text: String, _ buttons: String...) -> NSAlert {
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

    static func tell(_ title: String, _ text: String) { _ = run(make(title, text)) }

    // MARK: Questions

    enum Leaving { case keep, turnOff, stay }

    /// The service goes on without the app, which nobody would notice later.
    static func leaving(_ status: DaemonStatus, _ ending: Ending) -> NSAlert {
        // The service puts a closed Mac to sleep without the app.
        let follows = status.choice.until != nil && !status.sleepsAtOnce && status.next(ending) ?? .nothing != .nothing
        var text = [
            follows
                ? tr(
                    "화면 밝기 조절, 알림, Wi-Fi 다시 연결, 시간이 끝난 뒤의 동작은 멈춥니다.",
                    "Dimming, notifications, reconnecting Wi-Fi and what you chose for when the time is up all stop.")
                : tr("화면 밝기 조절, 알림, Wi-Fi 다시 연결은 멈춥니다.", "Dimming, notifications and reconnecting Wi-Fi stop.")
        ]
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

    static func askLeaving(_ status: DaemonStatus, _ ending: Ending) -> Leaving {
        switch run(leaving(status, ending)) {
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

    /// Where to save a file, or `nil` if the user cancelled.
    static func askWhere(_ name: String) -> URL? {
        let panel = NSSavePanel()
        panel.appearance = .lidward
        panel.nameFieldStringValue = name
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// macOS has the last word on login items and notifications.
    static func allowInSettings(_ title: String, _ text: String, open: () -> Void) {
        let alert = make(title, text, Words.systemSettings, Words.cancel)
        if run(alert) == .alertFirstButtonReturn { open() }
    }

    // MARK: Failures

    static func notSaved() {
        tell(
            tr("바꾸지 못했습니다", "Couldn’t change it"),
            tr("관리자 계정으로 다시 시도하세요.", "Try again from an administrator account."))
    }

    static func notExported() {
        tell(tr("내보내지 못했습니다", "Couldn’t export it"), tr("다른 폴더를 골라 다시 시도하세요.", "Try again with another folder."))
    }

    /// The installer refuses places where others could replace the service, and
    /// names the command that repairs them.
    static func installFailed(_ output: String) -> NSAlert {
        var text = tr(
            "전원을 연결하고 다시 시도하세요. 그래도 안 되면 덮개를 열고 하세요.",
            "Connect power and try again. If that doesn’t help, open the lid first.")
        if let repair = output.firstMatch(of: #/sudo chown root:wheel (.+?) && sudo chmod 755 \1/#) {
            let places = repair.1.replacing(" ", with: ", ")
            text =
                tr(
                    "\(places)의 내용을 관리자 암호 없이 바꿀 수 있습니다. 터미널에서 이 명령을 실행한 뒤 다시 시도하세요.",
                    "\(places) can be changed without an administrator password. Run this in Terminal, then try again."
                )
                + "\n\n\(repair.0)"
        }
        return make(tr("설치하지 못했습니다", "Couldn’t install"), text)
    }

    static func notInstalled(_ output: String) { _ = run(installFailed(output)) }

    static func stillChecking() {
        tell(tr("아직 확인 중입니다", "Still checking"), tr("잠시 후 다시 확인하세요.", "Look again in a moment."))
    }
}
