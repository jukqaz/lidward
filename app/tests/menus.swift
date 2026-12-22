// AppKit routes commands to a recorder. No live model, login item, panel, service or update is opened.
import AppKit

@main
enum MenuTests {
    private static var failed = false

    static func check(_ key: String, _ ok: Bool, _ evidence: String) {
        print("\(ok ? "PASS" : "FAIL")\t\(key)\t\(evidence)")
        if !ok { failed = true }
    }

    static func luminance(_ color: NSColor, on background: NSColor) -> Double {
        let c = color.usingColorSpace(.sRGB)!
        let b = background.usingColorSpace(.sRGB)!
        func linear(_ x: CGFloat, _ base: CGFloat) -> Double {
            let v = x * c.alphaComponent + base * (1 - c.alphaComponent)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.redComponent, b.redComponent) + 0.7152 * linear(c.greenComponent, b.greenComponent)
            + 0.0722 * linear(c.blueComponent, b.blueComponent)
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
        let app = NSApplication.shared
        app.appearance = NSAppearance(named: .darkAqua)
        app.appearance?.performAsCurrentDrawingAppearance { run() }
        exit(failed ? 1 : 0)
    }

    static func run() {
        var commands: [MenuCommand] = []
        let controller = StatusMenu { commands.append($0) }
        let menu = controller.menu
        let head = controller.header
        let standard = MenuSnapshot(
            status: DaemonStatus(
                fresh: true, installed: true, phase: "holding", sleepDisabled: true, owned: true, power: "AC",
                battery: 80,
                lidClosed: false, displayHeld: true, displayRequested: true, version: DaemonStatus.minimumServiceVersion
            ),
            measuredBrightness: 0.63, login: true)
        func render(_ edit: (inout MenuSnapshot) -> Void = { _ in }) {
            var snapshot = standard
            edit(&snapshot)
            controller.render(snapshot)
        }
        func click(_ item: NSMenuItem, _ command: MenuCommand) -> Bool {
            guard item.isEnabled, !item.isHidden, let parent = item.menu else { return false }
            commands.removeAll()
            parent.performActionForItem(at: parent.index(of: item))
            return commands == [command]
        }
        func visible() -> [NSMenuItem] { menu.items.filter { !$0.isHidden && !$0.isSeparatorItem } }
        render()
        let rows = visible()
        let delay = rows[1]
        let times = delay.submenu!
        let login = rows[2]
        let automatic = rows[3]
        let update = rows[4]
        let history = rows[5].submenu!
        let restart = rows[6]
        let menus = [menu, times, history]
        let icons = MenuBarIcon.Glyph.allCases.map(MenuBarIcon.image)
        check(
            "dark",
            menus.allSatisfy { $0.appearance?.name == .darkAqua } && icons.count == 3
                && icons.allSatisfy { $0.isTemplate && $0.size == NSSize(width: 20, height: 16) },
            "메뉴 \(menus.count)개 · 아이콘 \(icons.count)개")
        let names = [
            "미사용 시 밝기 낮추기", "로그인 시 실행", "자동 업데이트", "업데이트 확인…", "최근 기록", "FileVault 재시동…", "Lidward 종료",
        ]
        let sections = menu.items.filter(\.isSeparatorItem).count
        check(
            "structure",
            rows.dropFirst().map(\.title) == names && sections == 3
                && rows.filter(\.hasSubmenu).count == 2
                && [times, history].flatMap(\.items).allSatisfy { !$0.hasSubmenu },
            "명령 \(rows.count - 1)개 · 구분선 \(sections)개")
        let targets = menus.flatMap(\.items).filter { $0.action != nil }
        check(
            "native",
            rows[0].view === head && !rows[0].isEnabled && rows[0].action == nil
                && targets.allSatisfy {
                    $0.view == nil && ($0.hasSubmenu ? $0.submenu != nil : $0.target === controller)
                }, "기본 NSMenuItem \(targets.count)개 · 읽기 전용 헤더 1개")
        let background = NSColor.windowBackgroundColor
        let base = luminance(background, on: background)
        func contrast(_ color: NSColor) -> Double { (luminance(color, on: background) + 0.05) / (base + 0.05) }
        let text = min(
            contrast(head.title.textColor!), contrast(head.detail.textColor!), contrast(head.screen.textColor!))
        var symbol = contrast(head.dot.contentTintColor!)
        let defaultSize = menu.size
        var sizes = [defaultSize]
        var fits = true
        var states = true
        func verify(_ title: String, _ glyph: MenuBarIcon.Glyph, _ edit: (inout MenuSnapshot) -> Void) {
            var sample = standard
            edit(&sample)
            controller.render(sample)
            sizes.append(menu.size)
            let titleField = head.title
            let detail = head.detail
            fits =
                fits && titleField.frame.minX == detail.frame.minX && titleField.frame.minY > detail.frame.maxY
                && head.dot.frame.maxX < titleField.frame.minX
                && detail.frame.minX == head.screen.frame.minX && detail.frame.minY > head.screen.frame.maxY
                && [titleField, detail, head.screen].allSatisfy {
                    head.bounds.contains($0.frame) && $0.intrinsicContentSize.width <= $0.frame.width
                        && $0.intrinsicContentSize.height <= $0.frame.height
                }
            states = states && titleField.stringValue == title && sample.glyph == glyph && !detail.stringValue.isEmpty
            symbol = min(symbol, contrast(head.dot.contentTintColor!))
        }
        verify("잠자기 방지 중", .sun) { _ in }
        states = states && head.detail.stringValue == "전원 연결됨 · 배터리 80%"
        states = states && head.screen.stringValue == "덮개 열림 · 내장 화면 밝기 63%"
        verify("잠자기 방지 중", .sun) {
            $0.status.lidClosed = true
            $0.measuredBrightness = 0
        }
        states = states && head.screen.stringValue == "덮개 닫힘 · 내장 화면 밝기 0%"
        verify("잠자기 방지 중", .sun) {
            $0.status.lidClosed = true
            $0.measuredBrightness = 0.47
        }
        states = states && head.screen.stringValue.hasSuffix("47%")
        verify("잠자기 방지 중", .sun) {
            $0.status.lidClosed = nil
            $0.measuredBrightness = nil
        }
        states = states && head.screen.stringValue == "덮개 미확인 · 내장 화면 밝기 미확인"
        verify("잠자기 방지 중", .sun) {
            $0.status.discharging = true
            $0.status.battery = 100
        }
        states = states && head.detail.stringValue.contains("방전 중")
        for (phase, title) in [("released", "잠자기 허용"), ("battery-low", "배터리 보호"), ("thermal", "발열 보호")] {
            verify(title, phase == "released" ? .moon : .alert) {
                $0.status.phase = phase
                $0.status.power = "battery"
                $0.status.sleepDisabled = false
                $0.status.displayHeld = false
                $0.status.displayRequested = false
                $0.idleMinutes = 0
            }
        }
        verify("서비스 설치 필요", .alert) { $0.status = DaemonStatus() }
        verify("서비스 응답 없음", .alert) {
            $0.status.fresh = false
            $0.measuredBrightness = .nan
        }
        states = states && !head.screen.stringValue.contains("%") && !head.screen.stringValue.contains("열림")
        verify("화면 밝기 조절 재시도 중", .alert) { $0.panel = .retrying }
        verify("잠자기 방지 미확인", .alert) { $0.status.sleepDisabled = nil }
        verify("화면 밝기 조절 불가", .alert) { $0.brightnessAvailable = false }
        verify("외부 설정으로 잠자기 방지 중", .alert) { $0.status.owned = false }
        verify("잠자기 방지 출처 미확인", .alert) { $0.status.owned = nil }
        verify("서비스 버전 미확인", .alert) { $0.status.version = nil }
        verify("서비스 버전 미확인", .alert) { $0.status.version = "invalid" }
        check("contrast", text >= 4.5 && symbol >= 3, String(format: "글자 최저 %.2f∶1 · 상태 점 최저 %.2f∶1", text, symbol))
        check("states", states, "상태 \(sizes.count - 1)개 · 전원·배터리·덮개·실측 밝기")
        check("header", fits, "상태 영역 \(Int(head.frame.width))×\(Int(head.frame.height))pt")
        check(
            "size", sizes.allSatisfy { (240...300).contains($0.width) && (200...330).contains($0.height) },
            "기본 \(Int(defaultSize.width))×\(Int(defaultSize.height))pt · 최대 높이 \(Int(sizes.map(\.height).max()!))pt")

        var delays = true
        for value in [0, 1, 5, 10, 15, 30] {
            render { $0.idleMinutes = value }
            let expected = ["사용 안 함", "1분", "5분", "10분", "15분"] + (value == 30 ? ["30분"] : [])
            let checked = times.items.filter { $0.state == .on }
            delays =
                delays && times.items.map(\.title) == expected && checked.count == 1
                && delay.badge?.stringValue == checked[0].title && click(checked[0], .idle(value))
        }
        for (policy, phase) in [("off", "holding"), ("lid-closed", "holding"), ("always", "off")] {
            render {
                $0.status.version = "0.4.6"
                $0.status.phase = phase
                $0.status.displayHold = policy
                $0.idleMinutes = 30
            }
            delays =
                delays && !delay.isEnabled && times.items.allSatisfy { !$0.isEnabled }
                && delay.badge?.stringValue == "사용 불가" && delay.toolTip?.contains("전원 서비스") == true
            render { $0.idleMinutes = 30 }
            delays =
                delays && delay.isEnabled && delay.badge?.stringValue == "30분"
                && times.items.last?.state == .on && click(times.items.last!, .idle(30))
        }
        check("delays", delays, "시간 5종과 기존 30분 · 이전 서비스의 적용 불가 설정 3종")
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
        check("toggle", independent, "독립 조합 4종 · 명령 8회")
        render()
        var updates = click(update, .update)
        render { $0.updateBusy = true }
        updates = updates && !update.isEnabled && !automatic.isEnabled && update.title.contains("진행")
        render { $0.updateTitle = "0.5.2 업데이트" }
        updates = updates && update.title == "0.5.2 업데이트…" && click(update, .update)
        render { $0.updateTitle = "0.5.3 다시 설치" }
        updates = updates && update.title == "0.5.3 다시 설치…" && click(update, .update)
        render {
            $0.updateReady = false
            $0.updateNote = "지원하지 않음"
        }
        check(
            "updates",
            updates && !automatic.isEnabled && automatic.state == .off && !update.isEnabled && update.toolTip != nil,
            "업데이트 5개 상태")

        let event = LogEvent(date: Date(timeIntervalSince1970: 0), title: "Mac이 잠자기에서 깨어남")
        func firstNote(_ part: String) -> Bool {
            history.items[0].title.contains(part) && !history.items[0].isEnabled
                && history.items.last?.title == "로그 폴더 열기"
        }
        var notes = firstNote("불러오는 중")
        render { $0.recent = .init(events: [], complete: true) }
        notes = notes && firstNote("아직")
        render { $0.recent = .init(events: [], complete: false) }
        notes = notes && firstNote("읽을 수 없음")
        render { $0.recent = .init(events: [event], complete: false) }
        notes = notes && firstNote("일부") && history.items[1].title.contains(event.title)
        render { $0.recent = .init(events: [event], complete: true, refreshFailed: true) }
        var loads = 0
        controller.onHistoryOpen = { loads += 1 }
        controller.menuWillOpen(menu)
        let lazy = loads == 0 && history.delegate === controller
        controller.menuWillOpen(history)
        controller.menuDidClose(history)
        controller.menuDidClose(menu)
        check(
            "history",
            lazy && loads == 1 && notes && firstNote("갱신 실패") && history.items[1].title.contains(event.title),
            "하위 메뉴를 열 때만 읽기 · 중간 상태 5종")
        let raw = String(repeating: "X", count: 2000)
        let line = #"{"timestamp":"2026-01-01T03:04:05Z","event":"system_sleep","message":"\#(raw)"}"#
        let parsed = LogEvent.read(line).events
        render { $0.recent = .init(events: Array(repeating: event, count: 100), complete: true) }
        check(
            "bounds",
            history.numberOfItems == 7 && history.size.width <= 300 && history.items[0].title.contains(event.title)
                && parsed.map(\.title) == [event.title],
            "기록 100개 입력 · \(history.numberOfItems - 2)개 표시 · 폭 \(Int(history.size.width))pt")
        let logs = click(history.items.last!, .logs)
        render { $0.status = DaemonStatus() }
        var serviceOK = visible() == rows && update.title == "전원 서비스 설치…" && click(update, .service)
        render { $0.status.fresh = false }
        serviceOK = serviceOK && update.title == "전원 서비스 복구…" && click(update, .service)
        render { $0.status.version = "0.4.6" }
        serviceOK = serviceOK && update.title == "전원 서비스 업데이트…" && click(update, .service) && visible() == rows
        for version in [nil, "", "malformed"] {
            render { $0.status.version = version }
            serviceOK =
                serviceOK && update.title == "서비스 버전 다시 확인…" && click(update, .checkServiceVersion)
                && update.toolTip?.contains("버전 미확인") == true
        }
        render {
            $0.status.version = "0.4.6"
            $0.status.phase = "off"
            $0.status.owned = false
        }
        serviceOK = serviceOK && update.toolTip?.contains("Lidward 이외") == true
        render {
            $0.status.version = "0.4.6"
            $0.adminReady = false
        }
        serviceOK = serviceOK && !update.isEnabled && !restart.isEnabled
        render()
        check("service", serviceOK && update.title == "업데이트 확인…" && click(update, .update), "설치·복구·업데이트·버전 재확인 구분")
        render { $0.busy = true }
        let locked = [delay, login, automatic, update, restart, rows[7]].allSatisfy { !$0.isEnabled }
        render { $0.brightnessAvailable = false }
        check("safety", locked && !delay.isEnabled && login.isEnabled && restart.isEnabled, "작업 중 6개 제어 차단 · 밝기 불가 1개")
        let (alert, field) = FileVaultRestart.prompt()
        let buttons = alert.buttons
        let safe =
            buttons.count == 2 && buttons[0].title == "인증하고 지금 재시동" && buttons[1].title == "취소"
            && buttons[0].keyEquivalent != "\r" && alert.window.defaultButtonCell === buttons[1].cell
            && buttons[0].convert(buttons[0].bounds, to: nil).minY > buttons[1].convert(buttons[1].bounds, to: nil).maxY
        check(
            "restart",
            restart.submenu == nil && click(restart, .restart) && safe
                && alert.accessoryView === field && field.stringValue.isEmpty
                && !buttons[0].isEnabled && buttons[0].hasDestructiveAction
                && (try? verifyRestartInput()) == true && alert.informativeText.contains("이번만"),
            "보안 입력창 하나 · 실행 위 · 기본은 취소 · 두 인증 입력 분리 · 재시동 실행 없음")
        for _ in 0..<5 { render() }
        check(
            "commands",
            logs && click(rows[7], .quit) && rows[7].keyEquivalent == "q"
                && visible() == rows,
            "로그·종료 · 재표시 5회")
    }
}
