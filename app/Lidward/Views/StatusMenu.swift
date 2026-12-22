import AppKit

enum MenuCommand: Equatable {
    case service, checkServiceVersion
    case idle(Int)
    case login, automatic, update, logs, restart, quit
}

struct MenuSnapshot: Equatable {
    var status = DaemonStatus()
    var panel: BrightnessSession.State = .normal
    var brightnessAvailable = true
    var measuredBrightness: Float?
    var idleMinutes = 5
    var login = false
    var automatic = true
    var updateReady = true
    var updateBusy = false
    var updateTitle = "업데이트 확인"
    var updateNote: String?
    var adminReady = true
    var serviceAvailable = true
    var busy = false
    var recent: LogEvent.ReadResult?

    static let delays = [0, 1, 5, 10, 15]

    static func delayTitle(_ minutes: Int) -> String {
        minutes == 0 ? "사용 안 함" : "\(minutes)분"
    }

    var screenSummary: String {
        let lid: String =
            switch status.running ? status.lidClosed : nil {
            case true: "덮개 닫힘"
            case false: "덮개 열림"
            case nil: "덮개 미확인"
            }
        guard let level = measuredBrightness, (0...1).contains(level) else {
            return "\(lid) · 내장 화면 밝기 미확인"
        }
        return "\(lid) · 내장 화면 밝기 \(Int((level * 100).rounded()))%"
    }

    var title: String {
        if status.running && status.issue == nil {
            if panel == .retrying { return "화면 밝기 조절 재시도 중" }
            if panel == .checking { return "화면 밝기 확인 중" }
            if status.holding && !brightnessAvailable { return "화면 밝기 조절 불가" }
        }
        return status.title
    }

    var glyph: MenuBarIcon.Glyph {
        title != status.title ? .alert : MenuBarIcon.glyph(for: status)
    }
}

/// AppKit draws and tracks every command. Only read-only content uses label views.
final class MenuHeader: NSView {
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let screen = NSTextField(labelWithString: "")
    let dot = NSImageView()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 64))
        autoresizingMask = .width
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        dot.frame = NSRect(x: 12, y: 44, width: 10, height: 10)
        dot.imageScaling = .scaleProportionallyUpOrDown
        addSubview(dot)
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        for label in [detail, screen] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
        }
        for (label, y) in [(title, 40.0), (detail, 22.0), (screen, 5.0)] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.frame = NSRect(
                x: 28.5, y: y, width: bounds.width - 38, height: label === title ? 17 : 16)
            label.autoresizingMask = .width
            addSubview(label)
        }
    }

    required init?(coder: NSCoder) { nil }

    func set(_ state: MenuSnapshot) {
        title.stringValue = state.title
        detail.stringValue = state.status.summary
        screen.stringValue = state.screenSummary
        switch state.glyph {
        case .sun: dot.contentTintColor = .systemGreen
        case .moon: dot.contentTintColor = .secondaryLabelColor
        case .alert: dot.contentTintColor = .systemOrange
        }
    }
}

final class StatusMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "Lidward")
    let header = MenuHeader()
    private let idle = NSMenuItem()
    private let login = NSMenuItem()
    private let automatic = NSMenuItem()
    private let update = NSMenuItem()
    private let history = NSMenuItem()
    private let restart = NSMenuItem()
    private let quit = NSMenuItem()
    private let perform: (MenuCommand) -> Void
    private var previous: MenuSnapshot?
    var onUpdate: (() -> Void)?
    var onVisibilityChange: ((Bool) -> Void)?
    var onHistoryOpen: (() -> Void)?

    init(perform: @escaping (MenuCommand) -> Void) {
        self.perform = perform
        super.init()
        menu.autoenablesItems = false
        menu.appearance = NSAppearance(named: .darkAqua)
        menu.minimumWidth = header.frame.width
        let status = NSMenuItem()
        status.isEnabled = false
        status.view = header
        menu.addItem(status)
        menu.addItem(.separator())
        submenu(idle, "미사용 시 밝기 낮추기")
        add(login, "로그인 시 실행", .login)
        add(automatic, "자동 업데이트", .automatic)
        add(update, "업데이트 확인…", .update)
        menu.addItem(.separator())
        submenu(history, "최근 기록")
        history.submenu?.delegate = self
        add(restart, "FileVault 재시동…", .restart)
        menu.addItem(.separator())
        add(quit, "Lidward 종료", .quit)
        quit.keyEquivalent = "q"
        quit.toolTip = "메뉴와 화면 밝기 조절만 종료합니다. 전원 관리는 계속됩니다."
        menu.delegate = self
    }

    private func add(_ item: NSMenuItem, _ title: String, _ command: MenuCommand, to parent: NSMenu? = nil) {
        item.title = title
        item.target = self
        item.action = #selector(choose(_:))
        item.representedObject = command
        (parent ?? menu).addItem(item)
    }

    private func submenu(_ item: NSMenuItem, _ title: String) {
        let sub = NSMenu(title: title)
        sub.autoenablesItems = false
        sub.appearance = menu.appearance
        item.title = title
        item.submenu = sub
        menu.addItem(item)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === self.menu { onUpdate?() }
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === history.submenu { onHistoryOpen?() }
        if menu === self.menu { onVisibilityChange?(true) }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === self.menu { onVisibilityChange?(false) }
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard item.isEnabled, !item.isHidden, let command = item.representedObject as? MenuCommand else { return }
        perform(command)
    }

    @discardableResult func render(_ state: MenuSnapshot) -> Bool {
        guard previous != state else { return false }
        defer { previous = state }
        header.set(state)
        let available = !state.busy
        idle.isEnabled = available && state.brightnessAvailable && state.status.canSetIdleDimming
        if !state.status.running {
            idle.toolTip = "전원 서비스가 실행되면 설정할 수 있습니다."
        } else if !state.status.canSetIdleDimming {
            idle.toolTip = "현재 전원 서비스 설정에서는 덮개를 연 채 화면을 유지하지 않습니다. 전원 서비스를 업데이트하세요."
        } else if !state.brightnessAvailable {
            idle.toolTip = "내장 화면 밝기를 조절할 수 없습니다."
        } else {
            idle.toolTip = "덮개를 연 채 사용하지 않으면 내장 화면 밝기를 0%로 낮춥니다. 이미 2% 이하면 그대로 둡니다."
        }
        let badge = state.status.canSetIdleDimming ? MenuSnapshot.delayTitle(state.idleMinutes) : "사용 불가"
        if idle.badge?.stringValue != badge { idle.badge = NSMenuItemBadge(string: badge) }
        if previous?.idleMinutes != state.idleMinutes, let sub = idle.submenu {
            sub.removeAllItems()
            var delays = MenuSnapshot.delays
            // Preserve a previously selected 30-minute delay until another choice is made.
            if state.idleMinutes == 30 { delays.append(30) }
            for value in delays {
                let row = NSMenuItem()
                add(row, MenuSnapshot.delayTitle(value), .idle(value), to: sub)
                row.state = value == state.idleMinutes ? .on : .off
            }
        }
        for item in idle.submenu?.items ?? [] where item.isEnabled != idle.isEnabled {
            item.isEnabled = idle.isEnabled
        }
        login.state = state.login ? .on : .off
        login.isEnabled = available
        automatic.state = state.automatic && state.updateReady ? .on : .off
        automatic.isEnabled = available && state.updateReady && !state.updateBusy
        let versions = state.status.versionLabel(appVersion: appVersion)
        if state.status.serviceVersionUnknown {
            update.title = "서비스 버전 다시 확인…"
            update.representedObject = MenuCommand.checkServiceVersion
            update.isEnabled = available && !state.updateBusy
            update.toolTip = "\(versions)\n\(DaemonStatus.versionHelp)"
        } else if let action = state.status.serviceAction {
            update.title = action
            update.representedObject = MenuCommand.service
            update.isEnabled = available && state.serviceAvailable && state.adminReady && !state.updateBusy
            let note = state.status.running ? state.status.serviceWaitReason : nil
            update.toolTip = "\(versions)\n" + (note ?? "전원 관리를 위해 관리자 승인이 필요합니다.")
        } else {
            update.title = state.updateBusy ? "업데이트 진행 중…" : state.updateTitle + "…"
            update.representedObject = MenuCommand.update
            update.isEnabled = automatic.isEnabled
            update.toolTip = [versions, state.updateNote].compactMap { $0 }.joined(separator: "\n")
        }
        automatic.toolTip = state.updateReady ? nil : state.updateNote
        if previous == nil || previous?.recent != state.recent { showRecent(state.recent) }
        restart.isEnabled = available && state.adminReady && !state.updateBusy
        quit.isEnabled = available
        return true
    }

    private func showRecent(_ result: LogEvent.ReadResult?) {
        guard let sub = history.submenu else { return }
        sub.removeAllItems()
        // Disabled command titles are too faint for content people need to read.
        func note(_ text: String, time: String? = nil) {
            let title = NSMutableAttributedString()
            if let time {
                title.append(
                    NSAttributedString(
                        string: time + "   ",
                        attributes: [
                            .font: NSFont.monospacedDigitSystemFont(
                                ofSize: NSFont.smallSystemFontSize, weight: .regular),
                            .foregroundColor: NSColor.secondaryLabelColor,
                        ]))
            }
            title.append(
                NSAttributedString(
                    string: text,
                    attributes: [
                        .font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.labelColor,
                    ]))
            let label = NSTextField(labelWithAttributedString: title)
            label.sizeToFit()
            let height = max(24, label.frame.height + 4)
            let row = NSView(frame: NSRect(x: 0, y: 0, width: ceil(label.frame.width) + 28, height: height))
            label.setFrameOrigin(NSPoint(x: 14, y: floor((height - label.frame.height) / 2)))
            row.addSubview(label)
            let item = NSMenuItem(title: title.string, action: nil, keyEquivalent: "")
            item.view = row
            item.isEnabled = false
            sub.addItem(item)
        }
        if let result {
            if result.refreshFailed {
                note("갱신 실패 · 이전 기록 표시 중")
            } else if !result.complete {
                note(result.events.isEmpty ? "기록을 읽을 수 없음" : "일부 기록을 읽을 수 없음")
            } else if result.events.isEmpty {
                note("아직 기록이 없습니다")
            }
            let clock = DateFormatter()
            let events = result.events.prefix(5)
            clock.dateFormat = events.allSatisfy { Calendar.current.isDateInToday($0.date) } ? "HH:mm" : "MM/dd HH:mm"
            for event in events {
                note(event.title, time: clock.string(from: event.date))
            }
        } else {
            note("기록 불러오는 중…")
        }
        sub.addItem(.separator())
        add(NSMenuItem(), "로그 폴더 열기", .logs, to: sub)
    }
}
