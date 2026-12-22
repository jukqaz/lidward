import AppKit

/// Standard menus that open from the panel. AppKit draws and tracks every row.
final class PanelMenus: NSObject, NSMenuDelegate {
    let gear = NSMenu(title: "Lidward")
    let history = NSMenu()
    let power = NSMenu()
    let battery = NSMenu()
    private let idle = NSMenuItem()
    private let floor = NSMenuItem()
    private let login = NSMenuItem()
    private let automatic = NSMenuItem()
    private let update = NSMenuItem()
    private let restart = NSMenuItem()
    private let quit = NSMenuItem()
    private let perform: (MenuCommand) -> Void
    private var previous: MenuSnapshot?
    var onHistoryOpen: (() -> Void)?

    init(perform: @escaping (MenuCommand) -> Void) {
        self.perform = perform
        super.init()
        for menu in [gear, history, power, battery] { menu.autoenablesItems = false }
        history.delegate = self
        submenu(idle, tr("미사용 시 밝기 낮추기", "Dim When Idle"))
        submenu(floor, tr("배터리 멈춤 기준", "Battery Cutoff"))
        floor.toolTip = tr(
            "배터리로 쓰는 동안 이 잔량 아래로 내려가면 잠자기를 허용합니다.",
            "Lets your Mac sleep when the battery drops below this level.")
        add(restart, tr("FileVault 재시동…", "Restart with FileVault…"), .restart)
        gear.addItem(.separator())
        add(login, tr("로그인 시 실행", "Open at Login"), .login)
        add(automatic, tr("자동 업데이트", "Automatic Updates"), .automatic)
        add(update, "", .update)
        gear.addItem(.separator())
        add(quit, tr("Lidward 종료", "Quit Lidward"), .quit)
        quit.keyEquivalent = "q"
        quit.toolTip = tr(
            "메뉴와 화면 밝기 조절만 종료합니다. 전원 관리는 계속됩니다.",
            "Quits the menu and screen dimming. Power management keeps running.")
    }

    private func add(_ item: NSMenuItem, _ title: String, _ command: MenuCommand, to parent: NSMenu? = nil) {
        item.title = title
        item.target = self
        item.action = #selector(choose(_:))
        item.representedObject = command
        (parent ?? gear).addItem(item)
    }

    private func submenu(_ item: NSMenuItem, _ title: String) {
        let sub = NSMenu(title: title)
        sub.autoenablesItems = false
        item.title = title
        item.submenu = sub
        gear.addItem(item)
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === history { onHistoryOpen?() }
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard item.isEnabled, !item.isHidden, let command = item.representedObject as? MenuCommand else { return }
        perform(command)
    }

    func menu(_ list: PanelList) -> NSMenu {
        switch list {
        case .power: power
        case .battery: battery
        case .history: history
        case .gear: gear
        }
    }

    func render(_ state: MenuSnapshot) {
        guard previous != state else { return }
        defer { previous = state }
        let available = !state.busy
        idle.isEnabled = available && state.brightnessAvailable && state.status.canSetIdleDimming
        if !state.status.running {
            idle.toolTip = tr("전원 서비스가 실행되면 설정할 수 있습니다.", "Available once the power service runs.")
        } else if !state.status.canSetIdleDimming {
            idle.toolTip = tr("전원 서비스를 업데이트하면 설정할 수 있습니다.", "Update the power service to use this.")
        } else if !state.brightnessAvailable {
            idle.toolTip = tr("내장 화면 밝기를 조절할 수 없습니다.", "The built-in screen can’t be dimmed.")
        } else {
            idle.toolTip = tr(
                "덮개를 연 채 사용하지 않으면 내장 화면 밝기를 0%로 낮춥니다. 이미 2% 이하면 그대로 둡니다.",
                "Dims the built-in screen to 0% while the lid is open and nobody uses the Mac. Leaves 2% or less alone."
            )
        }
        var delays = MenuSnapshot.delays
        // Preserve a previously selected 30-minute delay until another choice is made.
        if state.idleMinutes == 30 { delays.append(30) }
        list(idle, delays, chosen: state.idleMinutes, title: MenuSnapshot.delayTitle, command: { .idle($0) })
        if !state.status.canSetIdleDimming { idle.badge = NSMenuItemBadge(string: tr("사용 불가", "Unavailable")) }
        floor.isEnabled = available && state.status.canChoose
        var floors = MenuSnapshot.floors
        if !floors.contains(state.status.floor) { floors = (floors + [state.status.floor]).sorted() }
        list(floor, floors, chosen: state.status.floor, title: { "\($0)%" }, command: { .floor($0) })

        login.state = state.login ? .on : .off
        login.isEnabled = available
        automatic.state = state.automatic && state.updateReady ? .on : .off
        automatic.isEnabled = available && state.updateReady && !state.updateBusy
        automatic.toolTip = state.updateReady ? nil : state.updateNote
        update.title = state.updateBusy ? tr("업데이트 진행 중…", "Updating…") : state.updateTitle + "…"
        update.isEnabled = automatic.isEnabled
        update.toolTip = [state.status.versionLabel(appVersion: appVersion), state.updateNote].compactMap { $0 }
            .joined(separator: "\n")
        restart.isEnabled = available && state.adminReady && !state.updateBusy
        quit.isEnabled = available
        if previous?.status.conditions != state.status.conditions || previous?.status.until != state.status.until
            || previous == nil
        {
            showSupplies(state.status)
        }
        if previous == nil || previous?.recent != state.recent { showRecent(state.recent) }
    }

    private func list(
        _ item: NSMenuItem, _ values: [Int], chosen: Int, title: (Int) -> String, command: (Int) -> MenuCommand
    ) {
        guard let sub = item.submenu else { return }
        if sub.items.map(\.title) != values.map(title) {
            sub.removeAllItems()
            for value in values { add(NSMenuItem(), title(value), command(value), to: sub) }
        }
        for (row, value) in zip(sub.items, values) {
            row.state = value == chosen ? .on : .off
            row.isEnabled = item.isEnabled
        }
        if item.badge?.stringValue != title(chosen) { item.badge = NSMenuItemBadge(string: title(chosen)) }
    }

    private func showSupplies(_ status: DaemonStatus) {
        power.removeAllItems()
        battery.removeAllItems()
        func row(_ menu: NSMenu, _ title: String, _ on: Bool, _ command: MenuCommand) {
            let item = NSMenuItem()
            add(item, title, command, to: menu)
            item.state = on ? .on : .off
        }
        let (plugged, waits) = (status.conditions.contains("ac"), status.conditions.contains("task"))
        let sleep = tr("잠자기", "Sleep")
        row(power, tr("켜 두기", "Stay On"), plugged, .power(true))
        row(power, sleep, !plugged, .power(false))

        row(battery, sleep, !waits && status.clock == nil, .battery(.sleep))
        row(battery, tr("작업이 끝날 때까지 켜 두기", "Stay On Until the Task Ends"), waits, .battery(.task))
        battery.items.last?.toolTip = tr(
            "Claude Code와 Codex가 일하는 동안, 또는 caffeinate 같은 터미널 도구가 잠자기를 막는 동안 켜 둡니다.",
            "While Claude Code or Codex works, or a command-line tool such as caffeinate blocks sleep.")
        battery.addItem(.separator())
        if let clock = status.clock {
            // The running timer. Choosing it again keeps it.
            let item = NSMenuItem(
                title: tr("\(clock)까지 켜 두기", "Stay On Until \(clock)"), action: nil, keyEquivalent: "")
            item.state = .on
            battery.addItem(item)
        }
        for minutes in MenuSnapshot.timers {
            let time = MenuSnapshot.duration(minutes)
            row(battery, tr("\(time) 동안 켜 두기", "Stay On for \(time)"), false, .battery(.minutes(minutes)))
        }
    }

    private func showRecent(_ result: LogEvent.ReadResult?) {
        history.removeAllItems()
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
            label.setFrameOrigin(NSPoint(x: 14, y: Foundation.floor((height - label.frame.height) / 2)))
            row.addSubview(label)
            let item = NSMenuItem(title: title.string, action: nil, keyEquivalent: "")
            item.view = row
            item.isEnabled = false
            history.addItem(item)
        }
        if let result {
            if result.refreshFailed {
                note(tr("갱신 실패 · 이전 기록 표시 중", "Couldn’t refresh · Showing earlier activity"))
            } else if !result.complete {
                note(
                    result.events.isEmpty
                        ? tr("기록을 읽을 수 없음", "Can’t read activity")
                        : tr("일부 기록을 읽을 수 없음", "Some activity can’t be read"))
            } else if result.events.isEmpty {
                note(tr("아직 기록이 없습니다", "No activity yet"))
            }
            let clock = DateFormatter()
            let events = result.events.prefix(5)
            clock.dateFormat = events.allSatisfy { Calendar.current.isDateInToday($0.date) } ? "HH:mm" : "MM/dd HH:mm"
            for event in events {
                note(event.title, time: clock.string(from: event.date))
            }
        } else {
            note(tr("기록 불러오는 중…", "Loading activity…"))
        }
        history.addItem(.separator())
        add(NSMenuItem(), tr("로그 폴더 열기", "Open Log Folder"), .logs, to: history)
    }
}
