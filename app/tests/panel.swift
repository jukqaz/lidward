// The real panel and menus, fed with sample states. Commands go to a recorder:
// no live model, login item, screen, service or update is opened.
import AppKit
import SwiftUI

@main
enum PanelTests {
    private static var failed = false

    static func check(_ key: String, _ ok: Bool, _ evidence: String) {
        print("\(ok ? "PASS" : "FAIL")\t\(key)\t\(evidence)")
        if !ok { failed = true }
    }

    // MARK: Samples

    static let holding = DaemonStatus(
        fresh: true, installed: true, phase: "holding", sleepDisabled: true, owned: true, power: "AC", battery: 80,
        lidClosed: false, displayHeld: true, displayRequested: true, version: DaemonStatus.minimumServiceVersion,
        thermalPressure: 0)
    static let end = Calendar.current.date(bySettingHour: 15, minute: 20, second: 0, of: Date())!

    static func snapshot(_ edit: (inout MenuSnapshot) -> Void = { _ in }) -> MenuSnapshot {
        var s = MenuSnapshot(status: holding, measuredBrightness: 0.63, login: true)
        edit(&s)
        return s
    }

    static func stopped(_ phase: String, _ s: inout MenuSnapshot) {
        s.status.phase = phase
        s.status.power = "battery"
        s.status.battery = phase == "battery-low" ? 19 : 64
        s.status.discharging = true
        s.status.sleepDisabled = false
        s.status.owned = false
        s.status.displayHeld = false
        s.status.displayRequested = false
        // On battery, only a chosen hold can be stopped.
        if phase != "released" { (s.status.conditions, s.status.until) = (["ac", "timer"], end) }
    }

    static func onBattery(_ s: inout MenuSnapshot) {
        s.status.power = "battery"
        s.status.discharging = true
        s.status.battery = 64
    }

    /// Every state a person can meet, with the light and icon it must show.
    static let states: [(name: String, light: MenuSnapshot.Light, glyph: MenuBarIcon.Glyph, state: MenuSnapshot)] = [
        ("power", .on, .on, snapshot()),
        (
            "timer", .on, .on,
            snapshot {
                onBattery(&$0)
                $0.status.conditions = ["ac", "timer"]
                $0.status.until = end
            }
        ),
        (
            "task", .on, .on,
            snapshot {
                onBattery(&$0)
                $0.status.conditions = ["ac", "task"]
                $0.status.task = "Claude Code"
            }
        ),
        (
            "idle", .off, .off,
            snapshot {
                stopped("released", &$0)
                $0.status.conditions = ["ac", "task"]
            }
        ),
        (
            "ahead", .on, .on,
            snapshot {
                $0.status.conditions = ["ac", "timer"]
                $0.status.until = end
            }
        ),
        (
            "ahead-task", .on, .on,
            snapshot {
                $0.status.conditions = ["ac", "task"]
                $0.status.task = "Codex"
            }
        ),
        ("ahead-idle", .on, .on, snapshot { $0.status.conditions = ["ac", "task"] }),
        (
            "tool", .on, .on,
            snapshot {
                onBattery(&$0)
                $0.status.conditions = ["task"]
                $0.status.task = "a-tool-with-a-really-long-name"
            }
        ),
        ("released", .off, .off, snapshot { stopped("released", &$0) }),
        ("heat", .stopped, .alert, snapshot { stopped("thermal", &$0) }),
        ("low", .stopped, .alert, snapshot { stopped("battery-low", &$0) }),
        ("limit", .stopped, .alert, snapshot { stopped("closed-limit", &$0) }),
        (
            "none", .off, .off,
            snapshot {
                stopped("released", &$0)
                $0.status.power = "AC"
                $0.status.discharging = false
                $0.status.conditions = []
            }
        ),
        ("install", .off, .alert, snapshot { $0.status = DaemonStatus() }),
        ("silent", .off, .alert, snapshot { $0.status.fresh = false }),
        ("old", .on, .alert, snapshot { $0.status.version = "0.5.5" }),
        ("version", .on, .alert, snapshot { $0.status.version = nil }),
        ("external", .on, .alert, snapshot { $0.status.owned = false }),
        ("owner", .on, .alert, snapshot { $0.status.owned = nil }),
        (
            "nopower", .on, .alert,
            snapshot {
                $0.status.power = "unknown"
                $0.status.battery = nil
            }
        ),
        ("unread", .off, .alert, snapshot { $0.status.sleepDisabled = nil }),
        (
            "starting", .off, .alert,
            snapshot {
                $0.status.sleepDisabled = false
                $0.status.pendingSleepDisabled = true
            }
        ),
        (
            "ending", .off, .alert,
            snapshot {
                stopped("released", &$0)
                $0.status.sleepDisabled = true
                $0.status.pendingSleepDisabled = false
            }
        ),
        (
            "left", .off, .alert,
            snapshot {
                stopped("released", &$0)
                $0.status.sleepDisabled = true
                $0.status.owned = true
            }
        ),
        ("screen", .on, .alert, snapshot { $0.status.displayHeld = false }),
        ("file", .on, .alert, snapshot { $0.status.settingsError = "bad" }),
        ("retry", .on, .alert, snapshot { $0.panel = .retrying }),
        ("checking", .on, .alert, snapshot { $0.panel = .checking }),
        ("nodim", .on, .alert, snapshot { $0.brightnessAvailable = false }),
        (
            "draining", .on, .on,
            snapshot {
                $0.status.discharging = true
                $0.status.battery = 100
            }
        ),
        ("busy", .on, .on, snapshot { $0.busy = true }),
    ]

    static func inBoth(_ body: () -> Bool) -> Bool {
        defer { Language.korean = true }
        return [true, false].allSatisfy {
            Language.korean = $0
            return body()
        }
    }

    static func hangul(_ text: String) -> Bool { text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } }

    static func texts(_ s: MenuSnapshot) -> [String] {
        [s.status.title, s.status.summary, s.footer, s.screenSummary, PanelView.question(), PanelView.nowLabel()]
            + s.supplies.flatMap { [$0.title, $0.value, $0.help] }
            + [s.serviceStep?.title, s.serviceStep?.note].compactMap { $0 }
    }

    // MARK: Measuring

    static func luminance(_ c: Palette.Tone) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
    }

    static func contrast(_ top: Palette.Tone, _ base: Palette.Tone) -> Double {
        let (a, b) = (luminance(top.over(base)), luminance(base))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    static func width(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    static func height(_ text: String, _ font: NSFont, in width: CGFloat) -> CGFloat {
        (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin,
            attributes: [.font: font]
        ).height
    }

    static func verifyRestartInput() throws -> Bool {
        let sample = UUID().uuidString + " 테스트 & <>"
        for invalid in ["", "a\nb", "a\rb", "a\0b", String(repeating: "x", count: 1024)] {
            if (try? FileVaultRestart.prepare(user: "fixture", password: invalid)) != nil { return false }
        }
        // Read only the prepared inputs. Never launch sudo or fdesetup in a test.
        let request = try FileVaultRestart.prepare(user: "fixture", password: sample)
        guard let admin = request.standardInput as? FileHandle, let vault = request.standardOutput as? FileHandle,
            admin.fileDescriptor != vault.fileDescriptor, request.arguments?.contains("-k") == true,
            request.arguments?.allSatisfy({ !$0.contains(sample) }) == true,
            request.environment?.values.allSatisfy({ !$0.contains(sample) }) == true,
            try admin.readToEnd() == Data((sample + "\n").utf8), let data = try vault.readToEnd()
        else { return false }
        let value = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
        return value == ["Username": "fixture", "Password": sample]
    }

    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        Language.korean = true
        MainActor.assumeIsolated {
            panel()
            menus()
            if let folder = ProcessInfo.processInfo.environment["LIDWARD_RENDER"] { render(to: folder) }
        }
        exit(failed ? 1 : 0)
    }

    // MARK: Panel

    @MainActor static func panel() {
        let icons = MenuBarIcon.Glyph.allCases.map(MenuBarIcon.image)
        let differs = Palette.dark.background != Palette.light.background && Palette.dark.text != Palette.light.text
        check(
            "appearance",
            differs && luminance(Palette.stage) < 0.01 && icons.count == 3
                && icons.allSatisfy { $0.isTemplate && $0.size == NSSize(width: 20, height: 17) },
            "라이트·다크 색 구분 · 무대는 늘 어두움 · 템플릿 아이콘 \(icons.count)개")

        var text = Double.infinity
        var shape = Double.infinity
        for p in [Palette.dark, .light] {
            let tile = p.fill.over(p.background)
            for (top, base) in [
                (p.text, p.background), (p.secondary, p.background), (p.text, tile), (p.secondary, tile),
                (p.onAmber, p.amber), (p.warning, p.background),
            ] { text = min(text, contrast(top, base)) }
            for (top, base) in [(p.amber, tile), (p.dim, tile), (p.secondary, tile)] {
                shape = min(shape, contrast(top, base))
            }
        }
        check(
            "contrast", text >= 4.5 && shape >= 3, String(format: "글자 최저 %.2f∶1 · 그래픽 최저 %.2f∶1", text, shape))

        let model = PanelModel()
        let host = NSHostingView(rootView: PanelView(model: model))
        var sizes: Set<String> = []
        var tallest: CGFloat = 0
        _ = inBoth {
            for item in states {
                model.state = item.state
                host.layoutSubtreeIfNeeded()
                let size = host.fittingSize
                sizes.insert("\(Int(size.width))×\(Int(size.height))")
                tallest = max(tallest, size.height)
            }
            return true
        }
        check(
            "size", sizes.count == 1 && sizes.first?.hasPrefix("312×") == true && tallest <= 400,
            "상태 \(states.count)개 × 언어 2개 · \(sizes.sorted().joined(separator: ", "))pt")

        let inner = PanelView.width - 2 * PanelView.margin
        var tight: [String] = []
        func fit(_ text: String, _ font: NSFont, _ room: CGFloat) {
            if width(text, font) > room { tight.append("\(text) \(Int(width(text, font)))>\(Int(room))") }
        }
        _ = inBoth {
            for item in states {
                let s = item.state
                fit(s.status.title, PanelView.headline, inner)
                fit(s.status.summary, PanelView.detail, inner)
                fit(s.footer, PanelView.caption, inner - 54)
                for row in s.supplies {
                    let badge = row.now ? width(PanelView.nowLabel(), PanelView.badge) + 22 : 0
                    fit(row.value, PanelView.value, inner - 90 - width(row.title, PanelView.row) - badge)
                }
                if let step = s.serviceStep {
                    fit(step.title, PanelView.action, inner - 20)
                    if height(step.note, PanelView.caption, in: inner) > 32 { tight.append(step.note) }
                }
            }
            return true
        }
        check(
            "fit", tight.isEmpty,
            tight.isEmpty ? "두 언어의 모든 상태에서 잘리는 문구 없음" : Set(tight).sorted().joined(separator: " / "))

        let named = Dictionary(uniqueKeysWithValues: states.map { ($0.name, $0.state) })
        let bilingual =
            inBoth {
                states.allSatisfy { item in
                    var s = item.state
                    s.status.task = nil
                    s.updateTitle = tr("업데이트 확인", "Check for Updates")
                    return texts(s).filter { !$0.isEmpty }.allSatisfy { hangul($0) == Language.korean }
                }
            }
        Language.korean = false
        let english = PanelMenus { _ in }
        english.render(snapshot())
        let labels = [english.gear, english.history, english.power, english.battery].flatMap(\.items).flatMap {
            [$0.title, $0.toolTip ?? "", $0.badge?.stringValue ?? ""] + ($0.submenu?.items.map(\.title) ?? [])
        }
        let (restart, _) = FileVaultRestart.prompt()
        var remote = named["task"]!.status
        remote.lidClosed = true
        let leaving = AppModel.quitPrompt(remote)
        let alerts = [restart, leaving].flatMap { [$0.messageText, $0.informativeText] + $0.buttons.map(\.title) }
        let foreign = (labels + alerts).filter(hangul)
        Language.korean = true
        check(
            "language", bilingual && foreign.isEmpty, "한국어·영어 화면 문구 \(states.count)개 상태 · 영어 메뉴의 한글 \(foreign.count)개")

        let clock = named["timer"]!.status.clock ?? "?"
        let stays = "덮어도 계속 켜져 있습니다"
        let words = [
            ("power", stays, "충전기를 빼면 잠듭니다"), ("timer", stays, "\(clock)까지 켜 둔 뒤 잠듭니다"),
            ("task", stays, "Claude Code 작업이 끝나면 잠듭니다"), ("idle", "덮으면 잠듭니다", "진행 중인 작업이 없습니다"),
            ("ahead", stays, "충전기를 빼도 \(clock)까지 켜 둡니다"), ("ahead-task", stays, "충전기를 빼도 작업이 끝날 때까지 켜 둡니다"),
            ("ahead-idle", stays, "진행 중인 작업이 없어 충전기를 빼면 잠듭니다"),
            ("released", "덮으면 잠듭니다", "켜 두려면 ‘배터리’에서 고르세요"), ("none", "덮으면 잠듭니다", "켜 두려면 ‘충전 중’에서 고르세요"),
            ("heat", "뜨거워서 잠시 멈췄습니다", "식으면 다시 켜 둡니다"), ("low", "배터리가 부족해 멈췄습니다", "19% 남음 · 충전하면 다시 켜 둡니다"),
            ("limit", "4시간이 지나 멈췄습니다", "덮개를 열거나 충전하면 다시 켜 둡니다"),
            ("external", "다른 앱이 잠자기를 막습니다", "Lidward를 꺼도 잠들지 않습니다"),
            ("screen", "화면이 잠길 수 있습니다", "전원 연결됨 · 배터리 80%"),
            ("draining", stays, "전원 연결됨 · 방전 중 · 100%"),
        ].filter { named[$0.0]?.status.title != $0.1 || named[$0.0]?.status.summary != $0.2 }.map(\.0)
        let wrong = words + states.filter { $0.state.light != $0.light || $0.state.glyph != $0.glyph }.map(\.name)
        check(
            "states", wrong.isEmpty,
            wrong.isEmpty
                ? "상태 \(states.count)개의 빛·아이콘 · 상황별 제목과 다음 한 줄 15개" : "불일치 " + wrong.joined(separator: ", "))

        var rows = true
        for power in ["AC", "battery", "unknown"] {
            for task in [nil, "make"] {
                for on in [[], ["ac"], ["task"], ["timer"], ["ac", "task", "timer"]] {
                    let s = snapshot {
                        $0.status.power = power
                        $0.status.task = task
                        $0.status.conditions = on
                        $0.status.until = on.contains("timer") ? end : nil
                    }
                    let battery = on.contains("timer") ? "\(clock)까지" : on.contains("task") ? "작업이 끝날 때까지" : "잠자기"
                    let stays = on.contains("timer") || (on.contains("task") && task != nil)
                    rows =
                        rows && s.supplies.map(\.now) == [power == "AC", power == "battery"]
                        && s.supplies.map(\.value) == [on.contains("ac") ? "켜 두기" : "잠자기", battery]
                        && s.status.keepsAwake == (power == "AC" ? on.contains("ac") : stays)
                }
            }
        }
        rows = rows && named["silent"]!.supplies.allSatisfy { !$0.now }
        // Real clicks on the hosted panel, in a window nobody sees.
        var commands: [MenuCommand] = []
        var lists: [PanelList] = []
        model.perform = { commands.append($0) }
        model.open = { list, _ in lists.append(list) }
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 312, height: 400), styleMask: .borderless,
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        func click(_ state: MenuSnapshot, _ x: CGFloat, _ fromBottom: CGFloat) {
            model.state = state
            host.layoutSubtreeIfNeeded()
            window.setContentSize(host.fittingSize)
            RunLoop.main.run(until: .now + 0.05)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard
                    let event = NSEvent.mouseEvent(
                        with: type, location: NSPoint(x: x, y: fromBottom), modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                else { continue }
                window.sendEvent(event)
            }
            RunLoop.main.run(until: .now + 0.05)
        }
        // Heights from the bottom: margin, footer, gap, then two rows of 44.
        let (batteryRow, powerRow): (CGFloat, CGFloat) = (16 + 20 + 16 + 22, 16 + 20 + 16 + 67)
        for x in [40.0, 156, 280] { for y in [powerRow, batteryRow] { click(named["timer"]!, x, y) } }
        click(snapshot(), 255, 26)
        click(snapshot(), 285, 26)
        let taps = lists == [.power, .battery, .power, .battery, .power, .battery, .history, .gear] && commands.isEmpty
        check("conditions", rows && taps, "조합 30개의 두 줄 표시 · 실제 클릭 \(lists.count)회")

        commands = []
        lists = []
        var service = true
        for (name, title, command) in [
            ("install", "전원 서비스 설치…", MenuCommand.service), ("silent", "전원 서비스 복구…", .service),
            ("old", "전원 서비스 업데이트…", .service), ("version", "서비스 버전 다시 확인", .checkServiceVersion),
        ] {
            guard let state = named[name], let step = state.serviceStep else {
                service = false
                continue
            }
            commands = []
            click(state, 156, powerRow + 24)
            service = service && step.title == title && step.enabled && commands == [command] && !state.status.canChoose
        }
        for edit in [
            { $0.adminReady = false }, { $0.serviceAvailable = false }, { $0.busy = true }, { $0.updateBusy = true },
        ]
            as [(inout MenuSnapshot) -> Void]
        {
            var state = named["old"]!
            edit(&state)
            commands = []
            click(state, 156, powerRow + 24)
            service = service && state.serviceStep?.enabled == false && commands.isEmpty
        }
        check("service", service && named["power"]?.serviceStep == nil, "설치·복구·업데이트·버전 확인 클릭 4회 · 차단 4회")
        commands = []
        for y in [powerRow, batteryRow] { click(named["busy"]!, 156, y) }
        let locked = commands.isEmpty && lists.isEmpty
        window.orderOut(nil)

        let size = NSSize(width: 312, height: 357)
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let placed = [(-5.0, 8.0), (700, 700), (1430, 1120)].allSatisfy { x, expected in
            let f = PanelWindow.frame(size: size, icon: NSRect(x: x, y: 876, width: 24, height: 24), screen: screen)
            return f.minX == expected && f.maxY == 870 && screen.contains(f)
        }
        check("placement", placed, "왼쪽 끝·가운데·오른쪽 끝에서 화면 안에 표시")
        func quits(_ typed: String, _ plain: String, _ flags: NSEvent.ModifierFlags) -> Bool {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: typed, charactersIgnoringModifiers: plain, isARepeat: false, keyCode: 12
            ).map(PanelWindow.quits) ?? false
        }
        if !quits("q", "q", .command) || !quits("q", "ㅂ", .command) || !quits("Q", "Q", [.command, .capsLock])
            || quits("q", "q", []) || quits("q", "q", [.command, .control])
        {
            print("FAIL  Command-Q")
            failed = true
        }

        let menus = PanelMenus { commands.append($0) }
        menus.render(named["busy"]!)
        let items = menus.gear.items.filter { !$0.isSeparatorItem }
        let blocked = items.allSatisfy { !$0.isEnabled }
        check("safety", locked && blocked, "작업 중 두 줄과 메뉴 \(items.count)개 차단")
    }

    // MARK: Menus

    @MainActor static func menus() {
        var commands: [MenuCommand] = []
        let menus = PanelMenus { commands.append($0) }
        func render(_ edit: (inout MenuSnapshot) -> Void = { _ in }) { menus.render(snapshot(edit)) }
        func click(_ item: NSMenuItem, _ command: MenuCommand) -> Bool {
            guard item.isEnabled, !item.isHidden, let parent = item.menu else { return false }
            commands.removeAll()
            parent.performActionForItem(at: parent.index(of: item))
            return commands == [command]
        }
        render()
        let rows = menus.gear.items.filter { !$0.isSeparatorItem }
        let names = [
            "미사용 시 밝기 낮추기", "배터리 멈춤 기준", "FileVault 재시동…", "로그인 시 실행", "자동 업데이트", "업데이트 확인…", "Lidward 종료",
        ]
        guard rows.map(\.title) == names else {
            check("structure", false, rows.map(\.title).joined(separator: ", "))
            return
        }
        let (delay, floor, restart, login, automatic, update, quit) = (
            rows[0], rows[1], rows[2], rows[3], rows[4], rows[5], rows[6]
        )
        let targets = [menus.gear, menus.power, menus.battery, menus.history].flatMap(\.items).filter {
            $0.action != nil
        }
        check(
            "structure",
            menus.gear.items.filter(\.isSeparatorItem).count == 2 && rows.filter(\.hasSubmenu).count == 2
                && targets.allSatisfy { $0.view == nil && ($0.hasSubmenu || $0.target === menus) }
                && click(quit, .quit) && quit.keyEquivalent == "q",
            "톱니 명령 \(rows.count)개 · 구분선 2개 · 기본 메뉴 행 \(targets.count)개")

        var choices = true
        for value in [0, 1, 5, 10, 15, 30] {
            render { $0.idleMinutes = value }
            let expected = ["사용 안 함", "1분", "5분", "10분", "15분"] + (value == 30 ? ["30분"] : [])
            let checked = delay.submenu!.items.filter { $0.state == .on }
            choices =
                choices && delay.submenu!.items.map(\.title) == expected && checked.count == 1
                && delay.badge?.stringValue == checked[0].title && click(checked[0], .idle(value))
        }
        for value in [10, 20, 35, 50] {
            render { $0.status.floor = value }
            let checked = floor.submenu!.items.filter { $0.state == .on }
            choices =
                choices && checked.map(\.title) == ["\(value)%"] && floor.badge?.stringValue == "\(value)%"
                && click(checked[0], .floor(value)) && floor.submenu!.items.count == (value == 35 ? 6 : 5)
        }
        render {
            $0.status.version = "0.5.5"
            $0.brightnessAvailable = false
        }
        choices = choices && !floor.isEnabled && !delay.isEnabled && floor.submenu!.items.allSatisfy { !$0.isEnabled }
        check("choices", choices, "밝기 시간 5종과 기존 30분 · 배터리 기준 5종과 직접 정한 값 · 적용 불가 시 비활성")

        // Both supply menus: titles, checkmark and command of every row.
        var supply = true
        func marks(_ menu: NSMenu) -> [String] { menu.items.filter { $0.state == .on }.map(\.title) }
        render()
        supply = supply && menus.power.items.map(\.title) == ["켜 두기", "잠자기"] && marks(menus.power) == ["켜 두기"]
        supply = supply && click(menus.power.items[0], .power(true)) && click(menus.power.items[1], .power(false))
        let battery: [(String, MenuCommand)] = [
            ("잠자기", .battery(.sleep)), ("작업이 끝날 때까지 켜 두기", .battery(.task)), ("30분 동안 켜 두기", .battery(.minutes(30))),
            ("1시간 동안 켜 두기", .battery(.minutes(60))), ("2시간 동안 켜 두기", .battery(.minutes(120))),
            ("4시간 동안 켜 두기", .battery(.minutes(240))),
        ]
        let choices6 = menus.battery.items.filter { !$0.isSeparatorItem }
        supply = supply && choices6.map(\.title) == battery.map(\.0) && marks(menus.battery) == ["잠자기"]
        for (item, row) in zip(choices6, battery) { supply = supply && click(item, row.1) }
        render { $0.status.conditions = ["task"] }
        supply = supply && marks(menus.power) == ["잠자기"] && marks(menus.battery) == ["작업이 끝날 때까지 켜 두기"]
        render {
            $0.status.conditions = ["ac", "timer"]
            $0.status.until = end
        }
        let running = menus.battery.items.firstIndex { $0.state == .on } ?? 0
        let clock = states.first { $0.name == "timer" }?.state.status.clock ?? "?"
        supply = supply && marks(menus.battery) == ["\(clock)까지 켜 두기"]
        commands.removeAll()
        menus.battery.performActionForItem(at: running)
        supply = supply && commands.isEmpty
        render {
            $0.status.conditions = ["ac", "timer"]
            $0.status.until = end.addingTimeInterval(3600)
        }
        supply = supply && marks(menus.battery) != ["\(clock)까지 켜 두기"] && marks(menus.battery).count == 1
        check("supplies", supply, "충전 중 2개·배터리 6개 명령 · 정한 시각 갱신 · 체크 하나")

        var independent = true
        for a in [true, false] {
            for b in [true, false] {
                render {
                    $0.login = a
                    $0.automatic = b
                }
                independent =
                    independent && (login.state == .on) == a && (automatic.state == .on) == b
                    && click(login, .login) && click(automatic, .automatic)
            }
        }
        render()
        var updates = independent && click(update, .update)
        render { $0.updateBusy = true }
        updates = updates && !update.isEnabled && !automatic.isEnabled && update.title.contains("진행")
        for title in ["0.6.1 업데이트", "0.6.2 다시 설치"] {
            render { $0.updateTitle = title }
            updates = updates && update.title == title + "…" && click(update, .update)
        }
        render {
            $0.updateReady = false
            $0.updateNote = "지원하지 않음"
        }
        check(
            "updates",
            updates && !automatic.isEnabled && automatic.state == .off && !update.isEnabled && update.toolTip != nil,
            "로그인·자동 업데이트 조합 4종 · 업데이트 5개 상태")

        let history = menus.history
        let event = LogEvent(date: Date(timeIntervalSince1970: 0), title: "Mac이 잠자기에서 깨어남")
        func firstNote(_ part: String) -> Bool {
            history.items[0].title.contains(part) && !history.items[0].isEnabled
                && history.items.last?.title == "로그 폴더 열기"
        }
        render()
        var notes = firstNote("불러오는 중")
        render { $0.recent = .init(events: [], complete: true) }
        notes = notes && firstNote("아직")
        render { $0.recent = .init(events: [], complete: false) }
        notes = notes && firstNote("읽을 수 없음")
        render { $0.recent = .init(events: [event], complete: false) }
        notes = notes && firstNote("일부") && history.items[1].title.contains(event.title)
        render { $0.recent = .init(events: [event], complete: true, refreshFailed: true) }
        notes = notes && firstNote("갱신 실패")
        var loads = 0
        menus.onHistoryOpen = { loads += 1 }
        menus.menuWillOpen(menus.gear)
        let lazy = loads == 0 && history.delegate === menus
        menus.menuWillOpen(history)
        let raw = String(repeating: "X", count: 2000)
        let line = #"{"timestamp":"2026-01-01T03:04:05Z","event":"system_sleep","message":"\#(raw)"}"#
        let parsed = LogEvent.read(line).events
        render { $0.recent = .init(events: Array(repeating: event, count: 100), complete: true) }
        check(
            "history",
            lazy && loads == 1 && notes && history.numberOfItems == 7 && history.size.width <= 300
                && parsed.map(\.title) == [event.title] && click(history.items.last!, .logs),
            "열 때만 읽기 · 중간 상태 5종 · 기록 100개 중 5개 표시 · 폭 \(Int(history.size.width))pt")

        let (alert, field) = FileVaultRestart.prompt()
        let buttons = alert.buttons
        let safe =
            buttons.count == 2 && buttons[0].title == "인증하고 지금 재시동" && buttons[1].title == "취소"
            && buttons[0].keyEquivalent != "\r" && alert.window.defaultButtonCell === buttons[1].cell
            && buttons[0].convert(buttons[0].bounds, to: nil).minY > buttons[1].convert(buttons[1].bounds, to: nil).maxY
        render()
        check(
            "restart",
            click(restart, .restart) && safe && alert.accessoryView === field && field.stringValue.isEmpty
                && !buttons[0].isEnabled && buttons[0].hasDestructiveAction
                && (try? verifyRestartInput()) == true && alert.informativeText.contains("이번만"),
            "보안 입력창 하나 · 실행 위 · 기본은 취소 · 두 인증 입력 분리 · 재시동 실행 없음")
    }

    // MARK: Pictures for review

    /// Capture the hosted panel itself, two rows of five states per picture.
    @MainActor static func render(to folder: String) {
        let shown = ["power", "timer", "task", "released", "ahead", "heat", "low", "limit", "install", "retry"]
        let model = PanelModel()
        let host = NSHostingView(rootView: PanelView(model: model))
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 312, height: 400), styleMask: .borderless,
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        window.orderFrontRegardless()
        for (korean, language) in [(true, "ko"), (false, "en")] {
            Language.korean = korean
            for (look, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                window.appearance = NSAppearance(named: look)
                var shots: [NSBitmapImageRep] = []
                for key in shown {
                    model.state = states.first { $0.name == key }!.state
                    host.layoutSubtreeIfNeeded()
                    window.setContentSize(host.fittingSize)
                    RunLoop.main.run(until: .now + 0.4)
                    guard
                        let shot = NSBitmapImageRep(
                            bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width) * 2,
                            pixelsHigh: Int(host.bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                            hasAlpha: true,
                            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
                    else { continue }
                    shot.size = host.bounds.size
                    host.cacheDisplay(in: host.bounds, to: shot)
                    // The window around the rounded panel must stay clear.
                    if shot.colorAt(x: 0, y: 0)?.alphaComponent != 0 { failed = true }
                    shots.append(shot)
                }
                let (w, h, gap) = (host.bounds.width * 2, host.bounds.height * 2, 48.0)
                let board = NSImage(
                    size: NSSize(width: 5 * (w + gap) + gap, height: 2 * (h + gap) + gap), flipped: false
                ) {
                    NSColor(white: name == "dark" ? 0.25 : 0.8, alpha: 1).setFill()
                    $0.fill()
                    for (i, shot) in shots.enumerated() {
                        shot.draw(
                            in: NSRect(
                                x: gap + Double(i % 5) * (w + gap), y: gap + Double(1 - i / 5) * (h + gap), width: w,
                                height: h)
                        )
                    }
                    return true
                }
                guard let tiff = board.tiffRepresentation,
                    let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
                else { continue }
                try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("panel-\(language)-\(name).png"))
            }
        }
        window.orderOut(nil)
        Language.korean = true
    }
}
