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
        // Nor may a control that waits for a real mouse stop the run for good.
        alarm(180)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        Language.korean = true
        MainActor.assumeIsolated {
            // One part, so that they can run side by side.
            switch CommandLine.arguments.dropFirst().first {
            case "looks":
                looks()
                words()
                dialogs()
            case "panel": panel()
            case "general": settings(.general)
            case "awake": settings(.awake)
            case "safety": settings(.safety)
            case "window":
                settings(.status)
                window()
            case "pictures": Pictures.save(to: CommandLine.arguments[2])
            default:
                check("part", false, "looks, panel, general, awake, safety, window or pictures <folder>")
            }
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

    /// Chooses the first other value of a menu, once in a sweep: macOS 26 keeps
    /// what was picked although nothing changed, and would then pick another.
    /// Only the main thread has menus.
    final class Picker: @unchecked Sendable {
        var y: CGFloat = 0
        var last: (titles: [String], y: CGFloat)?

        func pick(_ menu: NSMenu) {
            let titles = menu.items.map(\.title)
            if let last, last.titles == titles, abs(last.y - y) < 30 { return }
            last = (titles, y)
            if let i = menu.items.firstIndex(where: { $0.state == .off && !$0.isSeparatorItem }) {
                menu.performActionForItem(at: i)
            }
        }
    }

    /// A window nobody sees, with a recorder behind its controls.
    @MainActor final class Stand {
        let model = AppState()
        let window: NSWindow
        private let size: () -> NSSize
        private(set) var commands: [MenuCommand] = []
        private var menus: NSObjectProtocol?
        private let picker = Picker()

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
            // A menu closes at once, with its first other value chosen.
            menus = NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
            ) { [picker] note in
                guard let menu = note.object as? NSMenu else { return }
                RunLoop.main.perform(inModes: [.eventTracking]) { menu.cancelTrackingWithoutAnimation() }
                picker.pick(menu)
            }
        }

        func close() {
            menus.map(NotificationCenter.default.removeObserver)
            menus = nil
            window.orderOut(nil)
        }

        /// The size the window really takes.
        @discardableResult func show(_ state: MenuSnapshot) -> NSSize {
            model.state = state
            window.setContentSize(size())
            RunLoop.main.run(until: .now + 0.03)
            return window.frame.size
        }

        private func click(_ point: NSPoint) {
            // On macOS 26 the values in a form are text that can be selected. It
            // would wait for a real mouse.
            if window.contentView?.hitTest(point) is NSTextView { return }
            picker.y = point.y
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

        /// Clicks along a line and returns each command once, in order. The
        /// positions of single controls stay free to change.
        func sweep(from a: NSPoint, to b: NSPoint, step: CGFloat = 12) -> [MenuCommand] {
            commands = []
            picker.last = nil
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
        let family: [Icon] = [
            .open, .closed, .temperature, .battery(5), .battery(80), .powered, .unlimited, .power, .gear, .pause,
            .gauge, .apps, .tool, .log, .paused, .trouble, .slept, .woke, .update, .display,
        ]
        let symbols = Set(family.map(\.image).filter(\.isTemplate).compactMap(\.tiffRepresentation))
        check("symbols", symbols.count == family.count, "창 안의 기호 \(symbols.count)개가 모두 다르게 그려짐")
        let model = AppState()
        let dark = [PanelWindow(model: model), SettingsWindow(model: model), Dialogs.sleeping().window]
            .allSatisfy { $0.effectiveAppearance.name == .darkAqua }
        check(
            "appearance",
            dark && drawings.count == MenuBarIcon.Glyph.allCases.count
                && icons.allSatisfy { $0.isTemplate && $0.size == MenuBarIcon.size },
            "창 세 가지 모두 다크 · 서로 다른 템플릿 아이콘 \(drawings.count)개")

        let times = [
            "off": nil, "timer-off": "1:59:48", "timer-closed": "0:09", "unlimited": nil, "power": nil,
            "power-cut": "0:20", "heat": nil, "install": nil,
        ]
        let button = NSButton()
        let wrong = times.filter { name, time in
            var state = Samples.named(name)
            state.options.countdown = true
            let shown = state.menuTime
            MenuBarIcon.show(state, in: button)
            let wide = button.image?.size.width ?? 0 > MenuBarIcon.size.width
            state.options.countdown = false
            MenuBarIcon.show(state, in: button)
            return shown != time || wide != (time != nil) || state.menuTime != nil
                || button.image?.size != MenuBarIcon.size || button.image?.isTemplate != true
        }
        check(
            "menu bar", wrong.isEmpty,
            wrong.isEmpty ? "남은 시간은 아이콘 옆에 초까지, 나머지는 모두 같은 크기의 아이콘 하나" : "\(wrong.keys.sorted())")

        let text = contrast(Palette.on)
        check("contrast", text >= 4.5, String(format: "강조색 위 검은 글자 %.1f∶1", text))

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
        stand.close()
        let all = sizes.keys.sorted()
        let right = all.count == 3 && all.allSatisfy { $0.hasPrefix("320×") }
        check(
            "size", right,
            "상태 \(Samples.all.count)개 × 언어 2개 · 평소, 설치, 켜져 있는 이전 서비스 세 가지 크기 "
                + all.map { right ? $0 : "\($0)(\(sizes[$0] ?? ""))" }.joined(separator: ", ") + "pt")

        let frame = NSSize(width: 320, height: 240)
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let placed = [(-5.0, 8.0), (700, 700), (1430, 1112)].allSatisfy { x, expected in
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
            let end = $0.state.status.clock ?? ""
            return $0.state.headline != $0.headline || $0.state.glyph != $0.glyph
                || $0.state.note != $0.note.replacingOccurrences(of: "#", with: end)
        }
        check(
            "states", wrong.isEmpty,
            wrong.isEmpty
                ? "상태 \(Samples.all.count)개의 아이콘·큰 글자·설명"
                : wrong.map { "\($0.name): \($0.state.headline) / \($0.state.note)" }.joined(separator: ", "))

        // The time that is lit, and the reading that only the reason shows.
        let lit: [(String, Span, String?)] = [
            ("timer-off", .minutes(120), nil), ("timer-over", .minutes(60), nil), ("timer-other", .minutes(300), nil),
            ("unlimited", .minutes(0), nil), ("power", .power, nil), ("heat", .minutes(0), "46°C"),
            ("heat-macos", .minutes(0), nil), ("low-weak", .minutes(0), nil),
        ]
        let dark = lit.filter { name, span, quoted in
            var state = Samples.named(name)
            // “5%” is also in “25%”.
            if name == "low-weak" {
                (state.status.battery, state.status.choice.floor, state.status.minutes) = (5, 25, nil)
            }
            return state.span != span || state.quoted?.short != quoted
        }
        check("chosen", dark.isEmpty, dark.isEmpty ? "고른 시간과 이유에 나온 온도만 강조" : "\(dark.map(\.0))")

        // VoiceOver hears when it ends, and names it can say.
        Language.korean = false
        let cut = Samples.named("power-cut")
        let said = [
            Samples.named("timer-off").spoken.contains("Off at"), cut.spoken.contains("20 sec"),
            cut.spokenCountdown == "20 seconds", Samples.named("off").spokenCountdown.isEmpty,
            [Span.minutes(30), .minutes(60), .minutes(120), .power].map(\.spoken)
                == ["30 minutes", "1 hour", "2 hours", "If Plugged In"],
        ]
        Language.korean = true
        check("spoken", !said.contains(false), "VoiceOver에 끝나는 시각과 남은 유예, 풀어 쓴 시간 \(said)")

        let inner = PanelView.width - 2 * PanelView.space
        var tight: Set<String> = []
        func fit(_ text: String, _ font: NSFont, _ room: CGFloat) {
            if width(text, font) > room { tight.insert("\(text) \(Int(width(text, font)))>\(Int(room))") }
        }
        let spoken = inBoth {
            Samples.all.allSatisfy { item in
                let s = item.state
                // The switch, or the button for the service.
                let button = s.serviceStep.map { width($0.title, PanelView.label) + 38 } ?? 74
                if s.headline == s.countdown {
                    fit(s.headline, PanelView.time, inner - button)
                } else {
                    fit(s.headline, PanelView.word, (inner - button) / PanelView.shrink)
                }
                fit(s.note, PanelView.note, inner)
                let words = s.headline == s.countdown ? [] : [s.headline]
                return (words + [s.status.title, s.status.summary, s.note, s.spoken]).allSatisfy {
                    hangul($0) == Language.korean
                }
            }
        }
        _ = inBoth {
            // With the margins of a capsule, and a symbol where there is one.
            for minutes in Options.times + [15, 720] {
                fit(Span.minutes(minutes).title, PanelView.label, (inner - 3 * PanelView.gap) / 4 - 24)
            }
            for span in [Span.minutes(0), .power] {
                fit(span.title, PanelView.label, (inner - PanelView.gap) / 2 - 24 - 20)
            }
            fit(DaemonStatus.on, PanelView.label, inner - width(PanelView.turnOff(), PanelView.label) - 36)
            return true
        }
        check("fit", tight.isEmpty, tight.isEmpty ? "두 언어의 모든 상태에서 잘리는 문구 없음" : tight.sorted().joined(separator: " / "))

        // The widest line about the Mac still leaves a gap between its parts.
        var worst = Samples.holding
        (worst.battery, worst.thermalPressure, worst.celsius, worst.lidClosed) = (100, 3, 45, true)
        (worst.power, worst.minutes) = ("battery", 12 * 60 + 45)
        let vitals = inBoth {
            let used = worst.vitals.reduce(19) {
                let symbol = $1.symbol.image.size
                return $0 + symbol.width * 17 / symbol.height + 5 + width($1.short, PanelView.note) + PanelView.apart
            }
            let texts = [worst, Samples.named("unlimited-battery").status].flatMap {
                $0.vitals.dropFirst()
            }
            return used <= inner && texts.allSatisfy { hangul($0.title) == Language.korean }
        }
        check("vitals", vitals, "배터리·온도·덮개 한 줄이 두 언어에서 넘치지 않음")

        let labels = inBoth {
            let titles =
                UpdateMode.allCases.map(\.title) + LidAction.allCases.map(\.title)
                + Ending.allCases.map(\.title)
                + SettingsPane.allCases.map(\.title)
                + [Span.power, .minutes(0), .minutes(30), .minutes(60)].map(\.title)
                + [PanelView.settings(), PanelView.keep(), PanelView.howLong(), PanelView.turnOff()]
            return titles.allSatisfy { hangul($0) == Language.korean }
        }
        check("language", spoken && labels, "한국어·영어 상태 \(Samples.all.count)개와 단추 문구가 섞이지 않음")
    }

    // MARK: Panel

    @MainActor static func panel() {
        let stand = Stand { PanelView(model: $0) }
        let right = PanelView.width - 1
        // From the lower edge: the line about the Mac, two rows of times, the switch.
        let last = 2 * PanelView.space + PanelView.line + PanelView.control / 2
        let first = last + PanelView.control + PanelView.gap
        func head(_ height: CGFloat) -> CGFloat { height - PanelView.space - PanelView.line - PanelView.large / 2 }
        func sweep(_ y: CGFloat, step: CGFloat = 12) -> [MenuCommand] {
            stand.sweep(from: NSPoint(x: 20, y: y), to: NSPoint(x: right, y: y), step: step)
        }
        func press(_ name: String, _ edit: (inout MenuSnapshot) -> Void = { _ in }) -> [MenuCommand] {
            var state = Samples.named(name)
            edit(&state)
            let height = stand.show(state).height
            return [head(height), first, last].flatMap { sweep($0) }
        }

        // The switch gives what it would turn on, or off. Then every time.
        func times(_ minutes: [Int] = Options.times, power: Bool = true) -> [MenuCommand] {
            (minutes + [0]).map { .on(.minutes($0)) } + (power ? [.on(.power)] : [])
        }
        let wrongRows = [
            ("off", .on(.minutes(0)), true), ("unlimited", .off, true), ("timer-off", .off, true),
            ("unlimited-battery", .off, false), ("power", .off, true), ("power-off", .on(.power), true),
            ("power-wait", .on(.minutes(0)), false), ("power-cut", .off, true), ("heat", .off, false),
        ].filter { (item: (String, MenuCommand, Bool)) in press(item.0) != [item.1] + times(power: item.2) }
        check(
            "switch", wrongRows.isEmpty,
            wrongRows.isEmpty
                ? "어떤 상태에서도 켜기/끄기와 시간 고르기 · 배터리로 쓸 때는 전원 연결 동안만 막음" : "\(wrongRows.map { "\($0.0) \(press($0.0))" })")

        let earlier = [
            (15, [15, 60, 120, 300]), (240, [30, 60, 120, 240]), (720, [30, 60, 120, 720]), (60, Options.times),
        ]
        .filter { last, shown in
            press("off") { $0.lastTime = last } != [.on(.minutes(last))] + times(shown)
        }
        check("earlier time", earlier.isEmpty, "이전 버전에서 고른 15분·4시간·12시간은 다른 시간을 고를 때까지 그 자리에 남음")

        var wrong: [String] = []
        for item in Samples.all where item.state.serviceStep != nil {
            let height = stand.show(item.state).height
            let got = [head(height), last].flatMap { sweep($0, step: 16) }
            let service: [MenuCommand] = item.state.serviceStep?.enabled == true ? [.service] : []
            // Without the row that turns it off, nothing else is there.
            let lower: [MenuCommand] = item.state.status.canOnlyTurnOff && !item.state.busy ? [.off] : []
            if got != service + lower {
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
            wrong.isEmpty ? "설치·다시 설치·업데이트 단추 · 이전 서비스는 배터리에서도 끄기 · 할 수 없을 때 차단" : wrong.joined(separator: ", "))

        let locked = ["busy", "version"].allSatisfy { press($0).isEmpty }
        let line = PanelView.space + PanelView.line / 2
        let gear = [false, true].map { found in
            var state = Samples.named("power")
            state.updateFound = found
            stand.show(state)
            return sweep(line)
        }
        check(
            "safety", locked && gear == [[.settings(nil)], [.settings(.general)]],
            "작업 중이거나 버전을 모를 때 고르기 차단 · 톱니만 설정으로 이어짐")
        stand.close()
    }

    // MARK: Settings

    /// Clicks down the right edge, where a form keeps its controls.
    @MainActor static func column(
        _ pane: SettingsPane, _ x: CGFloat, _ state: MenuSnapshot, _ want: [MenuCommand]? = nil
    ) -> [MenuCommand] {
        let stand = Stand { SettingsView(pane: pane, model: $0) }
        let height = stand.show(state).height
        defer { stand.close() }
        func sweep() -> [MenuCommand] {
            stand.sweep(from: NSPoint(x: x, y: height - 2), to: NSPoint(x: x, y: 2), step: 9)
        }
        let got = sweep()
        if want == nil || got == want { return got }
        // On a busy Mac a form may take longer to be ready for the first click.
        RunLoop.main.run(until: .now + 0.5)
        return sweep()
    }

    @MainActor static func settings(_ tested: SettingsPane) {
        let edge = SettingsView.width - 38
        let sample = Samples.settings
        func chose(_ edit: (inout Choice) -> Void) -> MenuCommand {
            var choice = sample.status.choice
            edit(&choice)
            return .choose(choice)
        }
        func set(_ edit: (inout Options) -> Void) -> MenuCommand {
            var options = sample.options
            edit(&options)
            return .set(options)
        }
        var wrong: [String] = []
        var count = 0
        func expect(
            _ name: String, _ pane: SettingsPane, _ want: [MenuCommand],
            _ edit: (inout MenuSnapshot) -> Void = { _ in }
        ) {
            guard pane == tested else { return }
            var state = sample
            edit(&state)
            let got = column(pane, edge, state, want)
            count += want.count
            guard got != want else { return }
            let i = zip(got, want).prefix { $0 == $1 }.count
            wrong.append("\(name) \(got.count)/\(want.count) #\(i): \(i < got.count ? "\(got[i])" : "-")")
        }

        // Every control from top to bottom; a menu gives its first other value.
        let update: [MenuCommand] = [.update, set { $0.updates = .never }]
        let rest: [MenuCommand] = [
            .login(false), set { $0.countdown = false }, set { $0.alerts.paused = false }, set { $0.alerts.ending = 0 },
            set { $0.alerts.heat = 0 },
        ]
        expect("general", .general, update + rest + [.quit])
        expect("updating", .general, rest + [.quit]) { $0.updateBusy = true }
        expect("no updates", .general, rest + [.quit]) { $0.updateReady = false }
        expect("notices off", .general, update + rest + [.open(.notices), .quit]) {
            $0.noticesAllowed = false
        }
        expect("not at login", .general, update + [.login(true)] + rest.dropFirst() + [.quit]) { $0.login = false }
        expect("busy", .general, []) { $0.busy = true }

        let first = [chose { $0.onPower = false }, chose { $0.powerWait = 0 }, set { $0.ending = .screen }]
        let lid = [chose { $0.lid = .stay }]
        let wifi = [set { $0.wifiMinutes = 0 }]
        let idle = [set { $0.idleMinutes = 0 }]
        expect("awake", .awake, first + lid + wifi + idle)
        for (answer, more) in [(.atOnce, []), (.later, [.open(.lock)]), (.unknown, [.open(.lock)])]
            as [(ScreenLock.Answer, [MenuCommand])]
        {
            expect("lock \(answer)", .awake, first + lid + more + wifi + idle) { $0.screenLock = answer }
        }
        expect("no brightness", .awake, first + lid + wifi + idle) { $0.brightnessAvailable = false }
        // A screen left to macOS: its menu keeps it on again.
        expect("asleep", .awake, (first + lid + wifi).map(Self.asleep) + [.choose(sample.status.choice)]) {
            ($0.status.choice.display, $0.options.idleMinutes) = (false, 0)
        }
        // What has nothing to add is not there.
        var bare = sample
        (bare.status.choice.onPower, bare.status.choice.awakeClosed) = (false, false)
        expect(
            "awake bare", .awake,
            [
                chose { ($0.onPower, $0.awakeClosed) = (true, false) }, first[2],
                chose { ($0.onPower, $0.lid) = (false, .stay) },
            ]
                + idle
        ) { $0 = bare }
        expect("awake unknown", .awake, [first[2]] + wifi) { $0.status.version = nil }

        expect("safety", .safety, [chose { $0.closedHours = 1 }])
        expect("safety unknown", .safety, []) { $0.status.version = nil }
        expect("status", .status, [.export])
        expect("status busy", .status, []) { $0.busy = true }
        check(
            tested.rawValue, wrong.isEmpty,
            wrong.isEmpty ? "조작 \(count)번이 모두 제 값만 바꿈 · 할 수 없을 때는 해당 부분만 차단" : wrong.joined(separator: "\n\t"))

        // On the sliders' track, away from the sample values.
        guard tested == .awake || tested == .safety else { return }
        let moved = column(tested, SettingsView.width - 150, sample)
        func level(_ pick: (MenuCommand) -> Int?, _ range: ClosedRange<Int>, _ step: Int) -> String? {
            moved.lazy.compactMap(pick).first { range.contains($0) && $0 % step == 0 }.map { "\($0) (\(step) 단위)" }
        }
        let options = sample.options
        let choice = sample.status.choice
        let levels =
            tested == .awake
            ? [
                level(
                    { if case .set(let o) = $0, o.idleFloor != options.idleFloor { o.idleFloor } else { nil } },
                    Options.idleFloors, 5)
            ]
            : [
                level(
                    { if case .choose(let c) = $0, c.floor != choice.floor { c.floor } else { nil } }, Choice.floors, 5),
                level({ if case .choose(let c) = $0, c.heat != choice.heat { c.heat } else { nil } }, Choice.heats, 1),
            ]
        check(
            "slider", levels.allSatisfy { $0 != nil },
            "\(tested.title) " + levels.map { $0 ?? "없음" }.joined(separator: ", "))
    }

    private static func asleep(_ command: MenuCommand) -> MenuCommand {
        switch command {
        case .choose(var choice):
            choice.display = false
            return .choose(choice)
        case .set(var options):
            options.idleMinutes = 0
            return .set(options)
        default: return command
        }
    }

    @MainActor static func window() {
        let sample = Samples.settings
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
        stand.close()
        // Together with its title bar it fits the smallest built-in screen.
        let grows = heights[0] < heights[1] && heights[1] < heights[2] && heights[2] < 700
        let raw = String(repeating: "X", count: 2000)
        let line = #"{"timestamp":"2026-01-01T03:04:05.000Z","event":"system_sleep","message":"\#(raw)"}"#
        check(
            "history",
            grows && LogEvent.read(line).events.map(\.title) == ["깨어남"],
            "빈 목록과 채운 목록 구분 · 가장 길 때 \(Int(heights[2]))pt · 원문 숨김")

        let afternoon = Calendar.current.date(bySettingHour: 13, minute: 45, second: 0, of: .now) ?? .now
        let clocks = inBoth {
            let (twelve, day) = (
                SettingsView.when(afternoon, hours: .oneToTwelve),
                SettingsView.when(afternoon, hours: .zeroToTwentyThree)
            )
            return twelve.contains(tr("오후 1:45", "1:45")) && day.contains("13:45") && day.hasPrefix(tr("오늘", "Today"))
        }
        check("clock", clocks, "최근 기록의 시각이 Mac의 12·24시간제를 따름")

        let tall = SettingsPane.allCases.filter { pane in
            let stand = Stand { SettingsView(pane: pane, model: $0) }
            defer { stand.close() }
            return !inBoth { stand.show(sample).height < 700 }
        }
        check("height", tall.isEmpty, tall.isEmpty ? "모든 탭이 가장 작은 내장 화면에 들어감" : "\(tall)")

        // The note about 0 % is the only difference: idle dimming is off in both.
        let awake = Stand { SettingsView(pane: .awake, model: $0) }
        let notes = [true, false].map { can in
            awake.show(Samples.snapshot { ($0.options.idleMinutes, $0.brightnessAvailable) = (0, can) }).height
        }
        awake.close()
        check("brightness note", notes[1] < notes[0], "밝기를 바꿀 수 없는 화면에 0%를 약속하지 않음")

        let model = AppState()
        let window = SettingsWindow(model: model)
        let toolbar = window.toolbar?.items.count ?? 0
        let titled = SettingsPane.allCases.contains { $0.title == window.title }
        func key(_ typed: String, _ plain: String, _ flags: NSEvent.ModifierFlags) -> NSEvent? {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: typed, charactersIgnoringModifiers: plain, isARepeat: false, keyCode: 12)
        }
        func matches(_ typed: String, _ plain: String, _ flags: NSEvent.ModifierFlags) -> Bool {
            key(typed, plain, flags).map(Shortcut.quit.matches) ?? false
        }
        let keys =
            matches("q", "q", .command) && matches("q", "ㅂ", .command) && matches("Q", "Q", [.command, .capsLock])
            && !matches("q", "q", []) && !matches("q", "q", [.command, .control])
        check(
            "structure",
            keys && titled && toolbar >= SettingsPane.allCases.count && window.toolbarStyle == .preference
                && !window.styleMask.contains(.resizable) && !window.styleMask.contains(.miniaturizable),
            "설정 탭 \(SettingsPane.allCases.count)개 · 표준 설정 창 · 한글 자판에서도 ⌘Q")

        // Neither is seen: the panel is off the screen, the window transparent.
        let panel = PanelWindow(model: model)
        panel.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.alphaValue = 0
        let other = Stand { PanelView(model: $0) }
        for shown in [panel, window] { shown.orderFrontRegardless() }
        panel.watchClicks()
        let open = [other.window, window].map { clicked in
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: 4, y: 4), modifierFlags: [], timestamp: 0,
                windowNumber: clicked.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ).map(NSApp.sendEvent)
            return panel.isVisible
        }
        for shown in [panel, window] { shown.orderOut(nil) }
        other.close()
        check("click outside", open == [true, false], "설정 창을 누르면 패널이 닫힘 · 확인 창 같은 다른 창에는 열려 있음")
    }

    // MARK: Dialogs

    @MainActor static func dialogs() {
        var (remote, timed) = (Samples.holding, Samples.named("timer").status)
        remote.lidClosed = true
        // As `secure_folders` in src/install.rs says it and osascript passes it on.
        let folders = "/usr/local /usr/local/libexec"
        let command = "sudo chown root:wheel \(folders) && sudo chmod 755 \(folders)"
        let refusal =
            "0:52: execution error: lidward: install failed: \(folders) can be changed without sudo. "
            + "Repair it first: \(command) (1)"
        let words = inBoth {
            let alerts = [
                Dialogs.leaving(Samples.holding, .sleep), Dialogs.leaving(remote, .sleep),
                Dialogs.leaving(timed, .sleep), Dialogs.sleeping(),
            ]
            // macOS names their only button.
            let failures = [Dialogs.installFailed(""), Dialogs.installFailed(refusal)]
            let texts =
                alerts.flatMap { [$0.messageText, $0.informativeText] + $0.buttons.map(\.title) }
                + failures.flatMap { [$0.messageText, $0.informativeText] }
            return texts.allSatisfy { hangul($0) == Language.korean }
        }
        func text(_ status: DaemonStatus, _ ending: Ending) -> String {
            Dialogs.leaving(status, ending).informativeText
        }
        let warned = text(remote, .nothing) != text(Samples.holding, .nothing)
        // Only what the app does: it is missing without a time, without a
        // choice, and once the service puts a closed Mac to sleep.
        let after = "시간이 끝난 뒤의 동작"
        let named = text(timed, .sleep).contains(after) && text(timed, .screen).contains(after)
        timed.lidClosed = true
        let quiet = [text(timed, .sleep), text(Samples.holding, .sleep), text(Samples.named("timer").status, .nothing)]
            .allSatisfy { !$0.contains(after) }
        let shown = Dialogs.installFailed(refusal).informativeText
        let repair =
            shown.hasPrefix("/usr/local, /usr/local/libexec의 ") && shown.hasSuffix("\n\n" + command)
            && !Dialogs.installFailed("check external power").informativeText.contains("sudo")
        check(
            "dialogs", words && warned && named && quiet && repair,
            "확인 창 6개 두 언어 · 덮은 채 끄기 경고 · 시간이 끝난 뒤의 동작 · 폴더 권한 복구 명령")
    }
}
