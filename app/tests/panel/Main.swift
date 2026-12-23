// The real panel and settings window, fed with sample states. Commands go to a
// recorder: no live model, login item, screen, service or update is opened.
import AppKit
import SwiftUI

@main
enum PanelTests {
    private static var failed = false

    static func check(_ key: String, _ ok: Bool, _ evidence: String) {
        print("\(ok ? "PASS" : "FAIL")\t\(key)\t\(evidence)")
        if !ok { failed = true }
    }

    static func main() {
        // A crash must not swallow the results before it.
        setvbuf(stdout, nil, _IOLBF, 0)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        Language.korean = true
        MainActor.assumeIsolated {
            looks()
            words()
            panel()
            settings()
            dialogs()
            if CommandLine.arguments.count > 1 { Pictures.save(to: CommandLine.arguments[1]) }
        }
        exit(failed ? 1 : 0)
    }

    // MARK: Helpers

    static func inBoth(_ body: () -> Bool) -> Bool {
        defer { Language.korean = true }
        return [true, false].allSatisfy {
            Language.korean = $0
            return body()
        }
    }

    static func hangul(_ text: String) -> Bool { text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } }

    /// Of black text on a colour.
    static func contrast(_ color: Color) -> Double {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return 0 }
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let (r, g, b) = (linear(c.redComponent), linear(c.greenComponent), linear(c.blueComponent))
        return (0.2126 * r + 0.7152 * g + 0.0722 * b + 0.05) / 0.05
    }

    static func width(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// A window nobody sees, with a recorder behind its controls.
    @MainActor final class Stand {
        let model = AppState()
        let window: NSWindow
        private let size: () -> NSSize
        private(set) var commands: [MenuCommand] = []

        init(_ view: (AppState) -> some View) {
            window = NSWindow(
                contentRect: NSRect(x: -4000, y: -4000, width: 10, height: 10), styleMask: .borderless,
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingController(unconstrained: view(model))
            window.contentView = host.view
            size = { host.naturalSize }
            model.perform = { [unowned self] in commands.append($0) }
            window.orderFrontRegardless()
        }

        /// The size the window really takes.
        @discardableResult func show(_ state: MenuSnapshot) -> NSSize {
            model.state = state
            window.setContentSize(size())
            RunLoop.main.run(until: .now + 0.03)
            return window.frame.size
        }

        private func click(_ point: NSPoint) {
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
            // On macOS 26 SwiftUI uses AppKit controls, which take the release
            // from the queue themselves.
            NSApp.postEvent(up, atStart: false)
            window.sendEvent(down)
            let left = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
            left.map(window.sendEvent)
            RunLoop.main.run(until: .now + 0.004)
        }

        private var segments: NSSegmentedControl? {
            func find(_ view: NSView) -> NSSegmentedControl? {
                (view as? NSSegmentedControl) ?? view.subviews.lazy.compactMap(find).first
            }
            return window.contentView.flatMap(find)
        }
        var segment: Int? { segments?.selectedSegment }
        var locked: Bool { segments?.isEnabled == false }

        /// Chooses a segment. A synthetic click would wait for a real mouse.
        func pick(_ i: Int) -> [MenuCommand] {
            commands = []
            guard let segments else { return [] }
            segments.selectedSegment = i
            segments.sendAction(segments.action, to: segments.target)
            RunLoop.main.run(until: .now + 0.05)
            return commands
        }

        /// Clicks along a line and returns each command once, in order. The
        /// positions of single controls stay free to change.
        func sweep(from a: NSPoint, to b: NSPoint, step: CGFloat = 12) -> [MenuCommand] {
            commands = []
            let count = max(1, Int(max(abs(b.x - a.x), abs(b.y - a.y)) / step))
            for i in 0...count {
                let t = CGFloat(i) / CGFloat(count)
                click(NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
            return commands.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
        }
    }

    // MARK: Looks

    @MainActor static func looks() {
        let icons = MenuBarIcon.Glyph.allCases.map { MenuBarIcon.image($0) }
        let drawings = Set(icons.compactMap(\.tiffRepresentation))
        let model = AppState()
        let dark = [PanelWindow(model: model), SettingsWindow(model: model), Dialogs.sleeping().window]
            .allSatisfy { $0.effectiveAppearance.name == .darkAqua }
        check(
            "appearance",
            dark && drawings.count == 3
                && icons.allSatisfy { $0.isTemplate && $0.size == NSSize(width: 22, height: 18) },
            "창 세 가지 모두 다크 · 서로 다른 템플릿 등대 \(drawings.count)개")

        let text = min(contrast(Palette.sun), contrast(Palette.plain))
        check("contrast", text >= 4.5, String(format: "강조색 위 검은 글자 최저 %.1f∶1", text))

        let stand = Stand { PanelView(model: $0) }
        // Each size with the first state that has it.
        var sizes: [String: String] = [:]
        _ = inBoth {
            for item in Samples.all {
                let size = stand.show(item.state)
                let key = "\(Int(size.width))×\(Int(size.height))"
                if sizes[key] == nil { sizes[key] = "\(item.name) \(Language.korean ? "ko" : "en")" }
            }
            return true
        }
        stand.window.orderOut(nil)
        let all = sizes.keys.sorted()
        let right = all.count == 2 && all.allSatisfy { $0.hasPrefix("344×") }
        check(
            "size", right,
            "상태 \(Samples.all.count)개 × 언어 2개 · 평소와 설치 두 가지 크기 "
                + all.map { right ? $0 : "\($0)(\(sizes[$0] ?? ""))" }.joined(separator: ", ") + "pt")

        let frame = NSSize(width: 344, height: 334)
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let placed = [(-5.0, 8.0), (700, 700), (1430, 1088)].allSatisfy { x, expected in
            let f = PanelWindow.frame(size: frame, icon: NSRect(x: x, y: 876, width: 24, height: 24), screen: screen)
            return f.minX == expected && f.maxY == 870 && screen.contains(f)
        }
        let bar = NSRect(x: 700, y: 876, width: 24, height: 24)
        let waiting =
            PanelWindow.placed(bar, on: screen)
            && !PanelWindow.placed(NSRect(origin: .zero, size: bar.size), on: screen)
        check("placement", placed && waiting, "왼쪽 끝·가운데·오른쪽 끝에서 화면 안에 표시 · 아이콘이 자리 잡은 뒤 열림")
    }

    // MARK: Words

    static func words() {
        let wrong = Samples.all.filter {
            $0.state.status.title != $0.title || $0.state.note != $0.note || $0.state.sky != $0.sky
                || $0.state.glyph != $0.glyph
        }
        check(
            "states", wrong.isEmpty,
            wrong.isEmpty
                ? "상태 \(Samples.all.count)개의 하늘·아이콘·제목·설명"
                : wrong.map { "\($0.name): \($0.state.status.title) / \($0.state.note)" }.joined(separator: ", "))

        let inner = PanelView.width - 2 * (PanelView.margin + PanelView.padding)
        var tight: Set<String> = []
        func fit(_ text: String, _ font: NSFont, _ room: CGFloat) {
            if width(text, font) > room { tight.insert("\(text) \(Int(width(text, font)))>\(Int(room))") }
        }
        let spoken = inBoth {
            Samples.all.allSatisfy { item in
                let s = item.state
                let button = s.serviceStep.map { width($0.title, .systemFont(ofSize: 13)) + 38 } ?? 0
                let mark: CGFloat = s.glyph == .alert && s.serviceStep == nil ? 22 : 0
                fit(s.status.title, PanelView.title, inner - mark - button)
                for text in [s.status.summary, s.note] { fit(text, PanelView.note, inner - button) }
                return [s.status.title, s.status.summary, s.note].allSatisfy { hangul($0) == Language.korean }
            }
        }
        _ = inBoth {
            for mode in KeepMode.allCases { fit(mode.title, .systemFont(ofSize: 13, weight: .medium), inner / 3 - 16) }
            // Four equal buttons, with room for the cross in the picked one.
            let chip = (inner - width(PanelView.timer(), PanelView.note) - 6 - 4 * 6) / 4
            for minutes in MenuSnapshot.timers { fit(MenuSnapshot.timerTitle(minutes), PanelView.chip, chip - 14) }
            return true
        }
        check("fit", tight.isEmpty, tight.isEmpty ? "두 언어의 모든 상태에서 잘리는 문구 없음" : tight.sorted().joined(separator: " / "))

        // The widest line about the Mac still leaves a gap between its parts.
        var worst = Samples.holding
        (worst.battery, worst.thermalPressure, worst.celsius, worst.lidClosed) = (100, 3, 45, true)
        let vitals = inBoth {
            let used = worst.vitals.reduce(10) { $0 + 23 + 10 + width($1.short, PanelView.note) }
            let texts = [worst, Samples.named("always-battery").status].flatMap { $0.vitals.dropFirst() + [$0.usage!] }
            return used <= inner && texts.allSatisfy { hangul($0.title) == Language.korean }
        }
        check("vitals", vitals, "배터리·온도·덮개 한 줄이 두 언어에서 넘치지 않음")

        let labels = inBoth {
            let texts =
                KeepMode.allCases.flatMap { [$0.title, $0.next, $0.help] } + SettingsPane.allCases.map(\.title)
                + MenuSnapshot.closedHours.map(MenuSnapshot.hoursTitle)
                + [PanelView.settings(), PanelView.timer(), PanelView.keepAwake()]
                + MenuSnapshot.delays.map(MenuSnapshot.delayTitle) + MenuSnapshot.timers.map(MenuSnapshot.timerTitle)
                + [true, false].map { PanelView.timerHelp(30, picked: $0, then: .auto) }
            return texts.allSatisfy { hangul($0) == Language.korean }
        }
        check("language", spoken && labels, "한국어·영어 상태 \(Samples.all.count)개와 단추 문구가 섞이지 않음")
    }

    // MARK: Panel

    @MainActor static func panel() {
        let stand = Stand { PanelView(model: $0) }
        let right = PanelView.width - 1
        /// From the lower edge: the line about the Mac, a divider, the timers.
        func timers(_ state: MenuSnapshot) -> [MenuCommand] {
            stand.show(state)
            let y = PanelView.margin + 3 * PanelView.padding + PanelView.line + 14
            return stand.sweep(from: NSPoint(x: 90, y: y), to: NSPoint(x: right, y: y), step: 12)
        }

        let picked = KeepMode.allCases.enumerated().allSatisfy { i, mode in
            stand.show(Samples.snapshot { $0.status.mode = mode })
            return stand.segment == i
        }
        // A choice shows at once and goes back if the user cancels it.
        let sent = [(0, KeepMode.off), (2, .on)].allSatisfy { i, mode in
            stand.show(Samples.named("auto"))
            let command = stand.pick(i)
            stand.show(Samples.snapshot { $0.status.mode = mode })
            stand.show(Samples.named("auto"))
            return command == [.mode(mode)] && stand.segment == 1
        }
        check("choices", picked && sent, "고른 값 3개 표시 · 다른 값을 누르면 명령 하나 · 취소하면 원래 값")

        let four = MenuSnapshot.timers.map { MenuCommand.timer($0) }
        check(
            "timers",
            timers(Samples.named("auto")) == four && timers(Samples.named("heat")) == four
                && timers(Samples.named("timer")) == [.timer(30), .timer(nil), .timer(120), .timer(240)],
            "시간 단추 4개 · 켜 둔 시간은 다시 눌러 끝냄")

        var wrong: [String] = []
        for item in Samples.all where item.state.serviceStep != nil {
            let height = stand.show(item.state).height
            let slab = height - SkyView.horizon - 30
            let got = stand.sweep(from: NSPoint(x: 90, y: slab / 2), to: NSPoint(x: right, y: slab / 2), step: 16)
            if got != (item.state.serviceStep?.enabled == true ? [.service] : []) {
                wrong.append("\(item.name) \(got)")
            }
        }
        for edit in [{ $0.adminReady = false }, { $0.serviceAvailable = false }, { $0.updateBusy = true }]
            as [(inout MenuSnapshot) -> Void]
        {
            var state = Samples.named("install")
            edit(&state)
            if state.serviceStep?.enabled != false { wrong.append("blocked") }
        }
        check(
            "service", wrong.isEmpty,
            wrong.isEmpty ? "설치·다시 설치·업데이트 단추 · 할 수 없을 때 차단" : wrong.joined(separator: ", "))

        let locked = timers(Samples.named("busy")).isEmpty && stand.locked
        let blind = timers(Samples.named("version")).isEmpty
        let height = stand.show(Samples.named("auto")).height
        let gear = stand.sweep(from: NSPoint(x: 200, y: height - 26), to: NSPoint(x: right, y: height - 26))
        let line = PanelView.margin + PanelView.padding + PanelView.line / 2
        let details = stand.sweep(from: NSPoint(x: 30, y: line), to: NSPoint(x: right - 24, y: line), step: 40)
        check(
            "safety", locked && blind && gear == [.settings] && details == [.status],
            "작업 중이거나 버전을 모를 때 고르기 차단 · 톱니와 상태 줄은 늘 동작")
        stand.window.orderOut(nil)
    }

    // MARK: Settings

    /// Clicks down the right edge, where a form keeps its controls.
    @MainActor static func column(_ pane: SettingsPane, _ x: CGFloat, _ state: MenuSnapshot) -> [MenuCommand] {
        let stand = Stand { SettingsView(pane: pane, model: $0) }
        let height = stand.show(state).height
        defer { stand.window.orderOut(nil) }
        return stand.sweep(from: NSPoint(x: x, y: height - 2), to: NSPoint(x: x, y: 2), step: 9)
    }

    @MainActor static func settings() {
        let edge = SettingsView.width - 38
        let all: [MenuCommand] = [.update, .automatic, .login, .notify, .countdown, .restart, .quit]
        let order = column(.general, edge, Samples.settings)
        func general(_ edit: (inout MenuSnapshot) -> Void) -> [MenuCommand] {
            column(.general, edge, Samples.snapshot(edit))
        }
        let blocked =
            general { $0.updateBusy = true } == [.login, .notify, .countdown, .restart, .quit]
            && general { $0.updateReady = false } == [.login, .notify, .countdown, .restart, .quit]
            && general { $0.adminReady = false } == [.update, .automatic, .login, .notify, .countdown, .quit]
            && general { $0.busy = true }.isEmpty
        check("general", order == all && blocked, "단추 \(order.count)개가 제 명령을 보냄 · 업데이트 중, 지원 안 함, 작업 중에는 해당 단추만 차단")

        // On the sliders' track, away from the sample values.
        let track = SettingsView.width - 150
        let both = column(.awake, track, Samples.settings)
        let never = column(.awake, track, Samples.snapshot { $0.idleMinutes = 0 })
        let none = column(.awake, track, Samples.snapshot { $0.brightnessAvailable = false })
        var levels: [Int] = []
        if both.count == 2, case .idleFloor(let dim) = both[0], case .floor(let battery) = both[1] {
            levels = [dim, battery]
        }
        let range = zip(levels, [MenuSnapshot.idleFloors, MenuSnapshot.floors]).allSatisfy { value, allowed in
            allowed.contains(value) && value % 5 == 0
        }
        check(
            "sliders", levels.count == 2 && range && never == [both[1]] && none == [both[1]],
            "최소 밝기·배터리 기준 \(levels)% · 안 쓰거나 지원하지 않으면 밝기만 차단")

        // Only the last section: a click on a menu further up would wait for a choice.
        func lid(_ rows: CGFloat, _ edit: (inout MenuSnapshot) -> Void = { _ in }) -> [MenuCommand] {
            let stand = Stand { SettingsView(pane: .awake, model: $0) }
            stand.show(Samples.snapshot(edit))
            defer { stand.window.orderOut(nil) }
            return stand.sweep(from: NSPoint(x: edge, y: 20 + rows * 48), to: NSPoint(x: edge, y: 2), step: 9)
        }
        let secure =
            lid(2) == [.lockOnOpen(false), .wifi] && lid(2) { $0.screenLock = .atOnce } == [.lockOnOpen(false), .wifi]
            && lid(3) { $0.screenLock = .later } == [.lockOnOpen(false), .lockSettings, .wifi]
            && lid(3) { $0.screenLock = .unknown } == [.lockOnOpen(false), .lockSettings, .wifi]
            && lid(2) { ($0.screenLock, $0.status.lockOnOpen) = (.later, false) } == [.lockOnOpen(true), .wifi]
            && lid(2) { $0.status.version = nil } == [.wifi]
        check("lid", secure, "잠금·Wi-Fi 스위치 · macOS가 암호를 바로 묻지 않거나 모를 때 안내")

        let event = LogEvent(date: .now, kind: .on, title: "켜짐")
        let stand = Stand { SettingsView(pane: .status, model: $0) }
        let heights = [(0, 0), (6, 0), (6, LogEvent.limit)].map { apps, events in
            stand.show(
                Samples.snapshot {
                    $0.others = (0..<apps).map { "/usr/bin/tool\($0)" }
                    $0.recent = .init(events: Array(repeating: event, count: events), complete: true)
                }
            ).height
        }
        stand.window.orderOut(nil)
        // Together with its title bar it fits the smallest built-in screen.
        let grows = heights[0] < heights[1] && heights[1] < heights[2] && heights[2] < 700
        let raw = String(repeating: "X", count: 2000)
        let line = #"{"timestamp":"2026-01-01T03:04:05Z","event":"system_sleep","message":"\#(raw)"}"#
        check(
            "history",
            grows && LogEvent.read(line).events.map(\.title) == ["깨어남"],
            "빈 목록과 채운 목록 구분 · 가장 길 때 \(Int(heights[2]))pt · 원문 숨김")

        let model = AppState()
        let window = SettingsWindow(model: model)
        let toolbar = window.toolbar?.items.count ?? 0
        let titled = SettingsPane.allCases.contains { $0.title == window.title }
        func press(_ typed: String, _ plain: String, _ flags: NSEvent.ModifierFlags) -> NSEvent? {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: typed, charactersIgnoringModifiers: plain, isARepeat: false, keyCode: 12)
        }
        func matches(_ typed: String, _ plain: String, _ flags: NSEvent.ModifierFlags) -> Bool {
            press(typed, plain, flags).map(Shortcut.quit.matches) ?? false
        }
        let keys =
            matches("q", "q", .command) && matches("q", "ㅂ", .command) && matches("Q", "Q", [.command, .capsLock])
            && !matches("q", "q", []) && !matches("q", "q", [.command, .control])
        check(
            "structure",
            keys && titled && toolbar >= SettingsPane.allCases.count && window.toolbarStyle == .preference
                && !window.styleMask.contains(.resizable) && !window.styleMask.contains(.miniaturizable),
            "설정 탭 \(SettingsPane.allCases.count)개 · 표준 설정 창 · 한글 자판에서도 ⌘Q")
    }

    // MARK: Dialogs

    @MainActor static func dialogs() {
        var remote = Samples.holding
        remote.lidClosed = true
        let words = inBoth {
            let alerts = [
                Dialogs.leaving(Samples.holding), Dialogs.leaving(remote), Dialogs.sleeping(),
                FileVaultRestart.prompt().0,
            ]
            let texts = alerts.flatMap { [$0.messageText, $0.informativeText] + $0.buttons.map(\.title) }
            return texts.allSatisfy { hangul($0) == Language.korean }
        }
        let warned = Dialogs.leaving(remote).informativeText != Dialogs.leaving(Samples.holding).informativeText
        let (alert, field) = FileVaultRestart.prompt()
        let buttons = alert.buttons
        let safe =
            buttons.map(\.title) == ["재시동", "취소"] && buttons[0].keyEquivalent != "\r" && !buttons[0].isEnabled
            && buttons[0].hasDestructiveAction && alert.window.defaultButtonCell === buttons[1].cell
        check(
            "restart",
            words && warned && safe && alert.accessoryView === field && field.stringValue.isEmpty
                && (try? restartInput()) == true,
            "확인 창 4개 두 언어 · 덮은 채 끄기 경고 · 재시동 기본은 취소 · 두 인증 입력 분리")
    }

    static func restartInput() throws -> Bool {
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
}
