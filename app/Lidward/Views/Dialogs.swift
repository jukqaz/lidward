import AppKit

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

    enum Leaving { case turnOff, keep, stay }

    static func choices(_ status: DaemonStatus) -> [Leaving] {
        status.endsSession ? [.keep, .turnOff, .stay] : [.turnOff, .keep, .stay]
    }

    static func leaving(_ status: DaemonStatus, _ ending: Ending) -> NSAlert {
        let choices = choices(status)
        let off: String? =
            if status.endsSession {
                tr(
                    "The lid is closed, so turning off sleeps right away and ends any remote session.",
                    "덮개가 닫혀 있어 끄면 바로 절전되고 원격 연결도 끊깁니다.")
            } else if status.needsServiceUpdate {
                nil
            } else if status.choice.onPower {
                tr(
                    "Once off, plugging in won’t turn it on until you open Lidward again.",
                    "끄면 Lidward를 다시 열 때까지 전원을 연결해도 켜지지 않습니다.")
            } else {
                tr(
                    "Turning off also stops the service until you open Lidward again.",
                    "끄면 서비스도 멈추고, Lidward를 다시 열면 시작됩니다.")
            }
        let follows = status.choice.until != nil && !status.sleepsAtOnce && status.next(ending) ?? .nothing != .nothing
        let on =
            if !status.wanted, !status.holding {
                tr("Left on, it still turns on when you plug in.", "켜 두면 전원을 연결할 때 켜집니다.")
            } else if follows {
                tr(
                    "Left on, it no longer dims, notifies, reconnects Wi-Fi or acts when the time is up.",
                    "켜 두면 화면 밝기 조절, 알림, Wi-Fi 다시 연결, 시간이 끝난 뒤의 동작만 멈춥니다.")
            } else {
                tr(
                    "Left on, it no longer dims, notifies or reconnects Wi-Fi.",
                    "켜 두면 화면 밝기 조절, 알림, Wi-Fi 다시 연결만 멈춥니다.")
            }
        let alert = make(
            tr("Turn off before quitting?", "끄고 종료할까요?"), [off, on].compactMap { $0 }.joined(separator: "\n"))
        for choice in choices {
            switch choice {
            case .turnOff: alert.addButton(withTitle: tr("Turn Off and Quit", "끄고 종료"))
            case .keep: alert.addButton(withTitle: tr("Quit and Keep On", "켠 채로 종료"))
            case .stay: alert.addButton(withTitle: Words.cancel).keyEquivalent = "\u{1b}"
            }
        }
        return alert
    }

    static func askLeaving(_ status: DaemonStatus, _ ending: Ending) -> Leaving {
        let answer = run(leaving(status, ending)).rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let choices = choices(status)
        return choices.indices.contains(answer) ? choices[answer] : .stay
    }

    static func sleeping() -> NSAlert {
        let alert = make(
            tr("Your Mac will sleep right away", "절전 방지가 꺼지고 바로 절전됩니다"),
            tr("The lid is closed. Any remote session ends too.", "덮개가 닫혀 있습니다. 원격 연결도 끊깁니다."),
            Words.cancel, tr("Turn Off and Sleep", "끄고 절전"))
        alert.buttons.last?.hasDestructiveAction = true
        return alert
    }

    static func confirmSleep() -> Bool { run(sleeping()) == .alertSecondButtonReturn }

    static func sharing(_ lines: [String]) -> NSAlert {
        let alert = make(
            tr("Send the log to the developer?", "개발자에게 기록을 보낼까요?"),
            tr(
                "Once a day, with a random number instead of your name. This is what would be sent now. Turning it off deletes what was sent.",
                "하루 한 번, 이름 대신 임의 번호를 붙여 보냅니다. 아래가 지금 보낼 내용입니다. 끄면 보낸 기록도 지웁니다."),
            tr("Send", "보내기"), Words.cancel)
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 460, height: 200)
        if let text = scroll.documentView as? NSTextView {
            text.string =
                lines.isEmpty ? tr("Nothing yet", "아직 없음") : lines.joined(separator: "\n\n")
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            text.setAccessibilityLabel(tr("What would be sent", "보낼 내용"))
        }
        alert.accessoryView = scroll
        return alert
    }

    static func confirmSharing(_ lines: [String]) -> Bool { run(sharing(lines)) == .alertFirstButtonReturn }

    static func notRead() {
        tell(
            tr("The log can't be read", "기록을 읽지 못했습니다"),
            tr("Nothing is sent. Try again in a moment.", "아무것도 보내지 않습니다. 잠시 뒤 다시 시도해 주세요."))
    }

    static func askWhere(_ name: String) -> URL? {
        let panel = NSSavePanel()
        panel.appearance = .lidward
        panel.nameFieldStringValue = name
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func allowInSettings(_ title: String, _ text: String, open: () -> Void) {
        let alert = make(title, text, Words.systemSettings, Words.cancel)
        if run(alert) == .alertFirstButtonReturn { open() }
    }

    static func notSaved() {
        tell(
            tr("Couldn’t change it", "바꾸지 못했습니다"),
            tr("Try again from an administrator account.", "관리자 계정으로 다시 시도하세요."))
    }

    static func notExported() {
        tell(tr("Couldn’t export it", "내보내지 못했습니다"), tr("Try again with another folder.", "다른 폴더를 골라 다시 시도하세요."))
    }

    static func partlyExported() {
        tell(
            tr("Part of the log couldn’t be read", "일부 기록을 읽지 못했습니다"),
            tr("The file has only what could be read.", "읽은 기록만 파일에 저장했습니다."))
    }

    static func installFailed(_ output: String) -> NSAlert {
        var text = tr(
            "Connect power and try again. If that doesn’t help, open the lid first.",
            "전원을 연결하고 다시 시도하세요. 그래도 안 되면 덮개를 열고 하세요.")
        if let repair = output.firstMatch(of: #/sudo chown root:wheel (.+?) && sudo chmod 755 \1/#) {
            let places = repair.1.replacing(" ", with: ", ")
            text =
                tr(
                    "\(places) can be changed without an administrator password. Run this in Terminal, then try again.",
                    "\(places)의 내용을 관리자 암호 없이 바꿀 수 있습니다. 터미널에서 이 명령을 실행한 뒤 다시 시도하세요."
                )
                + "\n\n\(repair.0)"
        }
        return make(tr("Couldn’t install", "설치하지 못했습니다"), text)
    }

    static func notInstalled(_ output: String) { _ = run(installFailed(output)) }

    static func stillChecking() {
        tell(tr("Still checking", "아직 확인 중입니다"), tr("Look again in a moment.", "잠시 후 다시 확인하세요."))
    }
}
