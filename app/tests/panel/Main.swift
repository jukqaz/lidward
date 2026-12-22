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
            if let folder = ProcessInfo.processInfo.environment["LIDWARD_RENDER"] { Pictures.save(to: folder) }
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

    static func contrast(_ a: Palette.Tone, _ b: Palette.Tone) -> Double {
        func luminance(_ c: Palette.Tone) -> Double {
            func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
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
        let skies = MenuSnapshot.Sky.allCases.flatMap { sky in
            [ColorScheme.light, .dark].map { scheme in
                (Palette.above(sky, scheme) + Palette.below(sky, scheme)).map { "\($0)" }.joined()
            }
        }
        check(
            "appearance",
            Set(skies).count == 6 && drawings.count == 3
                && icons.allSatisfy { $0.isTemplate && $0.size == NSSize(width: 22, height: 18) },
            "서로 다른 하늘 \(Set(skies).count)개 · 서로 다른 템플릿 등대 \(drawings.count)개")

        let white = Palette.Tone(0xFFFFFF)
        let schemes: [ColorScheme] = [.light, .dark]
        let text = ([Palette.waiting] + schemes.map(Palette.accent)).map { contrast(white, $0) }.min() ?? 0
        let shape = schemes.map { contrast(white, Palette.alert($0)) }.min() ?? 0
        check("contrast", text >= 4.5 && shape >= 3, String(format: "흰 글자 최저 %.2f∶1 · 흰 그림 최저 %.2f∶1", text, shape))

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
                for text in [s.status.title, s.status.summary, s.note] {
                    fit(text, text == s.status.title ? PanelView.title : PanelView.note, inner - 48 - button)
                }
                return [s.status.title, s.status.summary, s.note].allSatisfy { hangul($0) == Language.korean }
            }
        }
        _ = inBoth {
            for mode in KeepMode.allCases { fit(mode.title, .systemFont(ofSize: 13, weight: .medium), inner / 3 - 16) }
            let chips = MenuSnapshot.timers.map { width(MenuSnapshot.timerTitle($0), PanelView.chip) + 18 }
            let used = width(PanelView.timer(), PanelView.note) + chips.reduce(0, +) + 6 * 5 + 12
            if used > inner { tight.insert("timers \(Int(used))>\(Int(inner))") }
            return true
        }
        check("fit", tight.isEmpty, tight.isEmpty ? "두 언어의 모든 상태에서 잘리는 문구 없음" : tight.sorted().joined(separator: " / "))

        let labels = inBoth {
            let texts =
                KeepMode.allCases.flatMap { [$0.title, $0.next, $0.help] } + SettingsPane.allCases.map(\.title)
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
        /// The timer row is the last one; the lower edge is the origin.
        func timers(_ state: MenuSnapshot) -> [MenuCommand] {
            stand.show(state)
            let y = PanelView.margin + PanelView.padding + 12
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
        check("safety", locked && blind && gear == [.settings], "작업 중이거나 버전을 모를 때 고르기 차단 · 톱니는 늘 동작")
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
        let all: [MenuCommand] = [.login, .notify, .automatic, .update, .restart, .quit]
        let order = column(.general, edge, Samples.settings)
        func general(_ edit: (inout MenuSnapshot) -> Void) -> [MenuCommand] {
            column(.general, edge, Samples.snapshot(edit))
        }
        let blocked =
            general { $0.updateBusy = true } == [.login, .notify, .restart, .quit]
            && general { $0.updateReady = false } == [.login, .notify, .restart, .quit]
            && general { $0.adminReady = false } == [.login, .notify, .automatic, .update, .quit]
            && general { $0.busy = true }.isEmpty
        check("general", order == all && blocked, "단추 \(order.count)개가 제 명령을 보냄 · 업데이트 중, 지원 안 함, 작업 중에는 해당 단추만 차단")

        // On the slider's track, away from the sample values.
        let track = SettingsView.width - 150
        let floor = column(.safety, track, Samples.settings)
        let dim = column(.screen, track, Samples.settings)
        let never = column(.screen, track, Samples.snapshot { $0.idleMinutes = 0 })
        let none = column(.screen, track, Samples.snapshot { $0.brightnessAvailable = false })
        var level: Int?
        var darkest: Int?
        if case .floor(let v)? = floor.first { level = v }
        if case .idleFloor(let v)? = dim.first { darkest = v }
        let range = [(level, MenuSnapshot.floors), (darkest, MenuSnapshot.idleFloors)].allSatisfy { value, allowed in
            value.map { allowed.contains($0) && $0 % 5 == 0 } ?? false
        }
        check(
            "sliders", range && floor.count == 1 && dim.count == 1 && never.isEmpty && none.isEmpty,
            "배터리 기준 \(level ?? -1)% · 최소 밝기 \(darkest ?? -1)% · 안 쓰거나 지원하지 않으면 차단")

        let shown = Stand { SettingsView(pane: .status, model: $0) }
        let event = LogEvent(date: .now, kind: .on, title: "켜짐")
        let heights = [0, 3].map { n in
            shown.show(
                Samples.snapshot {
                    $0.others = Array(repeating: "/usr/bin/caffeinate", count: n == 0 ? 0 : 1)
                    $0.recent = .init(events: Array(repeating: event, count: n), complete: true)
                }
            ).height
        }
        shown.window.orderOut(nil)
        let raw = String(repeating: "X", count: 2000)
        let line = #"{"timestamp":"2026-01-01T03:04:05Z","event":"system_sleep","message":"\#(raw)"}"#
        check(
            "history",
            heights[0] < heights[1] && LogEvent.read(line).events.map(\.title) == ["깨어남"],
            "빈 목록과 채운 목록 구분 · 원문 숨김")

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
