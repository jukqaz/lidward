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
            // One part, so that they can run side by side.
            switch CommandLine.arguments.dropFirst().first {
            case "looks":
                looks()
                words()
                dialogs()
            case "panel": panel()
            case "general": settings(.general)
            case "triggers":
                settings(.triggers)
                editor()
            case "screen": settings(.screen)
            case "safety": settings(.safety)
            case "window": window()
            case "pictures": Pictures.save(to: CommandLine.arguments[2])
            default:
                check("part", false, "looks, panel, general, triggers, screen, safety, window or pictures <folder>")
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
        /// Sheets that opened. Each closes at once, so that the rest stays in reach.
        private(set) var sheets = 0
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
            return fit()
        }

        @discardableResult func fit() -> NSSize {
            window.setContentSize(size())
            RunLoop.main.run(until: .now + 0.03)
            return window.frame.size
        }

        private func click(_ point: NSPoint) {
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
            if let sheet = window.attachedSheet {
                sheets += 1
                window.endSheet(sheet)
            }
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
        stand.close()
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
            // “Manual” with its longest time next to it, in half of the row.
            let time = Options.times.map { width(MenuSnapshot.timeTitle($0), PanelView.note) }.max() ?? 0
            let used = width(PanelView.manual(), PanelView.label) + 1 + time + 14 + 2 * PanelView.inset + 12
            let half = (inner - PanelView.gap) / 2
            if used > half { tight.insert("manual \(Int(used))>\(Int(half))") }
            return true
        }
        check("fit", tight.isEmpty, tight.isEmpty ? "두 언어의 모든 상태에서 잘리는 문구 없음" : tight.sorted().joined(separator: " / "))

        // The widest line about the Mac still leaves a gap between its parts.
        var worst = Samples.holding
        (worst.battery, worst.thermalPressure, worst.celsius, worst.lidClosed) = (100, 3, 45, true)
        let vitals = inBoth {
            let used = worst.vitals.reduce(10) { $0 + 23 + 10 + width($1.short, PanelView.note) }
            let texts = [worst, Samples.named("unlimited-battery").status].flatMap {
                $0.vitals.dropFirst() + [$0.usage!]
            }
            return used <= inner && texts.allSatisfy { hangul($0.title) == Language.korean }
        }
        check("vitals", vitals, "배터리·온도·덮개 한 줄이 두 언어에서 넘치지 않음")

        let labels = inBoth {
            let titles =
                Heat.allCases.map(\.title) + UpdateMode.allCases.map(\.title) + Trigger.Condition.allCases.map(\.title)
                + SettingsPane.allCases.map(\.title) + Options.times.map(MenuSnapshot.timeTitle)
                + Trigger.presets.map(\.title) + [
                    Trigger().title, Trigger.Hours().text, Trigger.Hours(days: [1, 4]).text,
                ]
            let panel =
                [PanelView.settings(), PanelView.manual(), PanelView.off(), PanelView.offHelp()]
                + [0, 30].map { PanelView.help($0, then: Samples.holding.next) }
            let texts = titles + panel
            return texts.allSatisfy { hangul($0) == Language.korean }
        }
        check("language", spoken && labels, "한국어·영어 상태 \(Samples.all.count)개와 단추 문구가 섞이지 않음")
    }

    // MARK: Panel

    @MainActor static func panel() {
        let stand = Stand { PanelView(model: $0) }
        let right = PanelView.width - 1
        // From the lower edge: the line about the Mac, a divider, the two buttons.
        let y = PanelView.margin + 3 * PanelView.padding + PanelView.line + 1 + PanelView.button / 2
        func row(_ name: String) -> [MenuCommand] {
            stand.show(Samples.named(name))
            return stand.sweep(from: NSPoint(x: 30, y: y), to: NSPoint(x: right, y: y))
        }

        // The menu gives its first time that isn't picked.
        let buttons = [("off", 0), ("trigger", 0), ("heat", 0), ("unlimited", 0), ("timer", 60), ("timer-long", 240)]
            .filter { name, time in row(name) != [.manual(time), .manual(15), .off] }
        check(
            "buttons", buttons.isEmpty,
            buttons.isEmpty ? "어떤 상태에서도 수동 · 시간 고르기 · 해제" : "\(buttons.map { "\($0.0) \(row($0.0))" })")

        // What is lit: by hand, off, or neither while a trigger keeps it on.
        let lit = [
            ("unlimited", true, false), ("timer", true, false), ("heat", true, false), ("off", false, true),
            ("power-off", false, true), ("power-wait", false, true), ("power", false, false), ("trigger", false, false),
        ].filter { name, manual, off in
            let state = Samples.named(name)
            return (state.manual, state.off) != (manual, off)
        }
        check("lit", lit.isEmpty, lit.isEmpty ? "수동·해제 표시 · 트리거로 켜지면 둘 다 비움" : "\(lit)")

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

        let locked = ["busy", "version"].allSatisfy { row($0).isEmpty }
        let height = stand.show(Samples.named("power")).height
        let gear = stand.sweep(from: NSPoint(x: 200, y: height - 26), to: NSPoint(x: right, y: height - 26))
        let line = PanelView.margin + PanelView.padding + PanelView.line / 2
        let details = stand.sweep(from: NSPoint(x: 30, y: line), to: NSPoint(x: right - 24, y: line), step: 40)
        check(
            "safety", locked && gear == [.settings(nil)] && details == [.settings(.status)],
            "작업 중이거나 버전을 모를 때 고르기 차단 · 톱니와 상태 줄은 늘 동작")
        stand.close()
    }

    // MARK: Settings

    /// Clicks down the right edge, where a form keeps its controls.
    @MainActor static func column(_ pane: SettingsPane, _ x: CGFloat, _ state: MenuSnapshot) -> [MenuCommand] {
        let stand = Stand { SettingsView(pane: pane, model: $0) }
        let height = stand.show(state).height
        defer { stand.close() }
        return stand.sweep(from: NSPoint(x: x, y: height - 2), to: NSPoint(x: x, y: 2), step: 9)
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
            let got = column(pane, edge, state)
            count += want.count
            guard got != want else { return }
            let i = zip(got, want).prefix { $0 == $1 }.count
            wrong.append("\(name) \(got.count)/\(want.count) #\(i): \(i < got.count ? "\(got[i])" : "-")")
        }

        // Every control from top to bottom; a menu gives its first other value.
        let update: [MenuCommand] = [.update, set { $0.updates = .never }]
        let looks: [MenuCommand] = [.login, set { $0.countdown = false }]
        let notices = [set { $0.notifyPause = false }, set { $0.notifyEnd = true }, set { $0.notifyChange = true }]
        let rest = looks + notices
        expect("general", .general, update + rest + [.restart, .quit])
        expect("updating", .general, rest + [.restart, .quit]) { $0.updateBusy = true }
        expect("no updates", .general, rest + [.restart, .quit]) { $0.updateReady = false }
        expect("no admin", .general, update + rest + [.quit]) { $0.adminReady = false }
        expect("notices off", .general, update + rest + [.noticeSettings, .restart, .quit]) {
            $0.noticesAllowed = false
        }
        expect("busy", .general, []) { $0.busy = true }

        let switches = sample.options.triggers.indices.map { i in set { $0.triggers[i].on.toggle() } }
        let linger = [chose { $0.linger = 0 }]
        expect("triggers", .triggers, [chose { $0.onPower = false }] + switches + linger)
        expect("triggers unknown", .triggers, []) { $0.status.version = nil }
        // The first entry of the menu is a preset that was deleted.
        expect(
            "deleted", .triggers,
            [chose { $0.onPower = false }]
                + switches.dropFirst().map { command in
                    guard case .set(var options) = command else { return command }
                    options.triggers.removeFirst()
                    return .set(options)
                } + [set { $0.triggers.append($0.triggers.removeFirst()) }] + linger
        ) { $0.options.triggers.removeFirst() }

        let idle = [set { $0.idleMinutes = 0 }, set { $0.idleMinutes = 1 }]
        let lock = [chose { $0.lockOnOpen = false }, chose { $0.lockAfter = 60 }]
        expect("screen", .screen, idle + lock)
        expect("no brightness", .screen, lock) { $0.brightnessAvailable = false }
        for (answer, more) in [(.atOnce, []), (.later, [.lockSettings]), (.unknown, [.lockSettings])]
            as [(ScreenLock.Answer, [MenuCommand])]
        {
            expect("lock \(answer)", .screen, idle + lock + more) { $0.screenLock = answer }
        }
        // A screen left to macOS: its menu keeps it on again.
        expect("asleep", .screen, [.choose(sample.status.choice)] + lock.map(Self.asleep)) {
            ($0.status.choice.display, $0.options.idleMinutes) = (false, 0)
        }
        expect("screen unknown", .screen, []) { $0.status.version = nil }

        let battery = [chose { $0.closedHours = 1 }]
        let heat = [
            chose { $0.heatWarm = .notify }, chose { $0.heatHot = .none }, chose { $0.heatAfter = 15 },
            chose { $0.heatEarly = false },
        ]
        let wifi = [
            set { $0.wifi = false }, set { $0.wifiAfter = 1 }, set { $0.wifiAgain = 5 },
            set { $0.wifiClosedOnly = false },
        ]
        expect("safety", .safety, battery + heat + wifi)
        expect("safety unknown", .safety, wifi) { $0.status.version = nil }
        check(
            tested.rawValue, wrong.isEmpty,
            wrong.isEmpty ? "조작 \(count)번이 모두 제 값만 바꿈 · 할 수 없을 때는 해당 부분만 차단" : wrong.joined(separator: "\n\t"))

        // Hotter never does less: the menu offers only a pause.
        if tested == .safety {
            var state = sample
            state.status.choice.heatWarm = .stop
            let less = column(.safety, edge, state).contains {
                if case .choose(let choice) = $0 { choice.heatHot != sample.status.choice.heatHot } else { false }
            }
            check("heat", !less, "더 뜨거울 때 덜 멈추는 값은 고를 수 없음")
        }

        // On the sliders' track, away from the sample values.
        guard tested == .screen || tested == .safety else { return }
        let level = column(tested, SettingsView.width - 150, sample).lazy.compactMap { command -> Int? in
            switch command {
            case .set(let o) where o.idleFloor != sample.options.idleFloor: o.idleFloor
            case .choose(let c) where c.floor != sample.status.choice.floor: c.floor
            default: nil
            }
        }.first
        let range = tested == .screen ? Options.idleFloors : Choice.floors
        check(
            "slider", level.map { $0 % 5 == 0 && range.contains($0) } ?? false,
            "\(tested.title) \(level ?? -1)% · 5% 단위")
    }

    /// The sheet for one trigger: nothing is sent before Done.
    @MainActor static func editor() {
        let state = Samples.settings
        /// What the buttons between two places send, if wanted after changing everything in the form.
        func commands(_ draft: Trigger, from a: CGFloat, to b: CGFloat, edit: Bool = false) -> [MenuCommand] {
            let stand = Stand { TriggerEditor(model: $0, draft: draft) }
            defer { stand.close() }
            stand.model.pickApps = { ["com.apple.Music", "com.apple.Terminal"] }
            let top = stand.show(state).height
            let x = TriggerEditor.width - 40
            let early = edit ? stand.sweep(from: NSPoint(x: x, y: top - 60), to: NSPoint(x: x, y: 60), step: 9) : []
            stand.fit()
            return early + stand.sweep(from: NSPoint(x: a, y: 30), to: NSPoint(x: b, y: 30))
        }
        let (left, cancel, done) = ((24.0, 60.0), (315.0, 335.0), (365.0, 395.0))
        let made = commands(Trigger(id: "new", on: true), from: done.0, to: done.1, edit: true)
        var added = false
        if made.count == 1, case .set(let options) = made[0], let last = options.triggers.last {
            added =
                options.triggers.dropLast() == state.options.triggers[...] && last.id == "new" && last.active
                && !last.apps.isEmpty
        }
        let meeting = state.options.triggers[1]
        var rest = state.options
        rest.triggers.remove(at: 1)
        let removal = commands(meeting, from: left.0, to: left.1)
        let deleted = removal == [.set(rest)]
        if !deleted || ProcessInfo.processInfo.environment["DBG"] != nil {
            func tree(_ v: NSView, _ window: NSWindow, _ depth: Int = 0) {
                let f = v.convert(v.bounds, to: nil)
                if v is NSControl || f.minY < 60 && f.height < 80 {
                    print(
                        "DBG tree \(depth) \(type(of: v)) \(NSStringFromRect(f)) \((v as? NSButton)?.title ?? "") hidden \(v.isHidden)"
                    )
                }
                for sub in v.subviews { tree(sub, window, depth + 1) }
            }
            for draft in [meeting, state.options.triggers[3], Trigger(id: "n", on: true, power: true)] {
                let stand = Stand { TriggerEditor(model: $0, draft: draft) }
                let size = stand.show(state)
                print("DBG \(draft.id) size \(size)")
                tree(stand.window.contentView!, stand.window)
                for x in stride(from: 24.0, to: 400, by: 12) {
                    let hit = stand.window.contentView!.hitTest(NSPoint(x: x, y: 30)).map { "\(type(of: $0))" } ?? "-"
                    stand.window.orderFrontRegardless()
                    let n = stand.sweep(from: NSPoint(x: x, y: 30), to: NSPoint(x: x, y: 30)).count
                    print("DBG x \(x) \(hit) \(n) \(stand.window.isVisible)")
                }
                stand.close()
            }
        }
        let cancelled = commands(meeting, from: cancel.0, to: cancel.1).isEmpty
        // Without a condition, or with hours but no day, it would never be met.
        let empty = [Trigger(id: "x", on: true), Trigger(id: "x", on: true, hours: .init(days: []))]
            .allSatisfy { commands($0, from: left.0, to: done.1).isEmpty }
        check(
            "editor", added && deleted && cancelled && empty,
            added && deleted && cancelled && empty
                ? "완료해야 바뀜 · 새로 만들기·삭제·취소 · 조건이 없으면 완료 불가"
                : "\(made) \(deleted) \(cancelled) \(empty)")

        // The buttons next to the switches open the sheet.
        let stand = Stand { SettingsView(pane: .triggers, model: $0) }
        let height = stand.show(state).height
        let sent = stand.sweep(
            from: NSPoint(x: SettingsView.width - 86, y: height),
            to: NSPoint(x: SettingsView.width - 86, y: height - 280),
            step: 9)
        stand.close()
        check("edit", sent.isEmpty && stand.sheets > 0, "편집 단추가 트리거 창을 엶 \(stand.sheets)")
    }

    private static func asleep(_ command: MenuCommand) -> MenuCommand {
        guard case .choose(var choice) = command else { return command }
        choice.display = false
        return .choose(choice)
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
        let line = #"{"timestamp":"2026-01-01T03:04:05Z","event":"system_sleep","message":"\#(raw)"}"#
        check(
            "history",
            grows && LogEvent.read(line).events.map(\.title) == ["깨어남"],
            "빈 목록과 채운 목록 구분 · 가장 길 때 \(Int(heights[2]))pt · 원문 숨김")

        let tall = SettingsPane.allCases.filter { pane in
            let stand = Stand { SettingsView(pane: pane, model: $0) }
            defer { stand.close() }
            return !inBoth { stand.show(sample).height < 700 }
        }
        check("height", tall.isEmpty, tall.isEmpty ? "모든 탭이 가장 작은 내장 화면에 들어감" : "\(tall)")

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
        var watched = Samples.named("trigger").status
        watched.choice.linger = 300
        let wait = Dialogs.leaving(watched).messageText.contains("7분")
        let warned = Dialogs.leaving(remote).informativeText != Dialogs.leaving(Samples.holding).informativeText
        let (alert, field) = FileVaultRestart.prompt()
        let buttons = alert.buttons
        let safe =
            buttons.map(\.title) == ["재시동", "취소"] && buttons[0].keyEquivalent != "\r" && !buttons[0].isEnabled
            && buttons[0].hasDestructiveAction && alert.window.defaultButtonCell === buttons[1].cell
        check(
            "restart",
            words && wait && warned && safe && alert.accessoryView === field && field.stringValue.isEmpty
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
