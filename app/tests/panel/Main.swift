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
        setvbuf(stdout, nil, _IOLBF, 0)
        alarm(180)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        Language.korean = false
        MainActor.assumeIsolated {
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

    static func inBoth(_ body: () -> Bool) -> Bool {
        defer { Language.korean = false }
        return [false, true].allSatisfy {
            Language.korean = $0
            return body()
        }
    }

    static func hangul(_ text: String) -> Bool { text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } }

    static func contrast(_ color: Color) -> Double {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return 0 }
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let (r, g, b) = (linear(c.redComponent), linear(c.greenComponent), linear(c.blueComponent))
        return (0.2126 * r + 0.7152 * g + 0.0722 * b + 0.05) / 0.05
    }

    static func width(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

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

        @discardableResult func show(_ state: MenuSnapshot) -> NSSize {
            model.state = state
            window.setContentSize(size())
            RunLoop.main.run(until: .now + 0.03)
            return window.frame.size
        }

        func color(at point: NSPoint) -> NSColor? {
            guard let view = window.contentView, let map = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                return nil
            }
            view.cacheDisplay(in: view.bounds, to: map)
            let scale = CGFloat(map.pixelsWide) / view.bounds.width
            return map.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB)
        }

        private func click(_ point: NSPoint) {
            if window.contentView?.hitTest(point) is NSTextView { return }
            picker.y = point.y
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
            NSApp.postEvent(up, atStart: false)
            window.sendEvent(down)
            let left = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
            left.map(window.sendEvent)
            RunLoop.main.run(until: .now + 0.004)
        }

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

    @MainActor static func looks() {
        let icons = MenuBarIcon.Glyph.allCases.map { MenuBarIcon.image($0) }
        let drawings = Set(icons.compactMap(\.tiffRepresentation))
        let family: [Icon] = [
            .open, .closed, .battery(5), .battery(80), .powered, .gear, .pause, .gauge, .tool, .log, .paused,
            .trouble, .slept, .woke, .update, .display,
        ]
        let symbols = Set(family.map(\.image).filter(\.isTemplate).compactMap(\.tiffRepresentation))
        check("symbols", symbols.count == family.count, "all \(symbols.count) symbols are drawn, each differently")
        let model = AppState()
        let dark = [PanelWindow(model: model), SettingsWindow(model: model), Dialogs.sleeping().window]
            .allSatisfy { $0.effectiveAppearance.name == .darkAqua }
        check(
            "appearance",
            dark && drawings.count == MenuBarIcon.Glyph.allCases.count
                && icons.allSatisfy { $0.isTemplate && $0.size == MenuBarIcon.size },
            "three dark windows, \(drawings.count) different template icons")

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
            wrong.isEmpty
                ? "the time left to the second next to the icon, everything else in one icon of the same size"
                : "\(wrong.keys.sorted())")

        let text = contrast(Palette.on)
        check("contrast", text >= 4.5, String(format: "black on the accent colour %.1f:1", text))

        let stand = Stand { PanelView(model: $0) }
        var sizes: [String: String] = [:]
        _ = inBoth {
            for item in Samples.all {
                let size = stand.show(item.state)
                let key = "\(Int(size.width))x\(Int(size.height))"
                if sizes[key] == nil { sizes[key] = "\(item.name) \(Language.korean ? "ko" : "en")" }
            }
            return true
        }
        stand.close()
        let all = sizes.keys.sorted()
        let right = all.count == 3 && all.allSatisfy { $0.hasPrefix("320x") }
        check(
            "size", right,
            "\(Samples.all.count) states in 2 languages, three sizes: usual, setup, an older service that is on "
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
        check(
            "placement", placed && waiting, "on the screen at the left, middle and right, once the icon has its place")
    }

    static func words() {
        let wrong = Samples.all.compactMap { item in
            let (state, story) = (item.state, item.state.story)
            let title = story.title.isEmpty ? state.countdown ?? "" : story.title
            let note = story.notes.joined(separator: ", ")
            let expected = item.note.replacingOccurrences(of: "#", with: state.status.clock ?? "")
            return (title, note, state.glyph) == (item.headline, expected, item.glyph)
                ? nil : "\(item.name): \(title) / \(note)"
        }
        check(
            "states", wrong.isEmpty,
            wrong.isEmpty ? "icon, title and notes of \(Samples.all.count) states" : wrong.joined(separator: "\n\t"))

        let spans: [(String, Span)] = [
            ("timer-off", .minutes(120)), ("timer-over", .minutes(60)), ("timer-other", .minutes(300)),
            ("unlimited", .minutes(0)), ("power", .power), ("heat", .minutes(0)),
        ]
        let strays = spans.filter { Samples.named($0.0).span != $0.1 }.map(\.0)
        check("chosen", strays.isEmpty, strays.isEmpty ? "the chosen time is marked" : "\(strays)")

        let poses: [(String, MacPose)] = [
            ("off", .init(face: .asleep)), ("timer-off", .init(face: .awake)),
            ("power-cut", .init(face: .awake, lid: .closed)), ("open-only-closed", .init(face: .asleep, lid: .closed)),
            ("other", .init(face: .awake)), ("other-closed", .init(face: .awake, lid: .closed)),
            ("display", .init(face: .awake)),
            ("heat", .init(face: .paused, lid: .closed)), ("low", .init(face: .paused)),
            ("install", .init(face: .asleep)), ("old", .init(face: .awake)),
        ]
        let unlike = poses.filter { Samples.named($0.0).pose != $0.1 }.map(\.0)
        check("pose", unlike.isEmpty, unlike.isEmpty ? "the drawn MacBook looks like the real one" : "\(unlike)")

        let cut = Samples.named("power-cut")
        let timed = Samples.named("timer-off")
        var dim = cut
        dim.status.displayHeld = false
        let said = [
            timed.spoken == "Keep Awake On, Off at \(timed.status.clock ?? "")", cut.spoken.contains("Unplugged"),
            cut.spokenInMenuBar.hasSuffix("Unplugged, turning off, 20 seconds"),
            cut.spokenInPanel.hasSuffix("Lid closed"),
            cut.spokenCountdown == "20 seconds", Samples.named("off").spokenCountdown.isEmpty,
            Samples.named("heat").spoken == "Paused: Heat, Battery at 46°C, Resumes below 42°C",
            Samples.named("low-unread").spoken == "Paused: Battery Unreadable, Resumes when plugged in",
            dim.spokenInMenuBar == dim.spoken && dim.spokenCountdown.isEmpty,
            Samples.named("install").spoken == "Setup Needed, Needs an admin password once",
            [Span.minutes(30), .minutes(60), .minutes(120), .power].map(\.spoken)
                == ["30 minutes", "1 hour", "2 hours", "If Plugged In"],
        ]
        check("spoken", !said.contains(false), "VoiceOver says the end, the wait, the cause and whole units \(said)")

        let spoken = inBoth {
            Samples.all.allSatisfy { item in
                let story = item.state.story
                return ([story.title] + story.notes + [item.state.status.title, item.state.spoken])
                    .allSatisfy { $0.isEmpty || hangul($0) == Language.korean }
            }
        }

        var tight: Set<String> = []
        func fit(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ room: CGFloat) {
            let used = width(text, .systemFont(ofSize: size, weight: weight))
            if used > room { tight.insert("\(text) \(Int(used))>\(Int(room))") }
        }
        _ = inBoth {
            for item in Samples.all {
                let (story, room) = (item.state.story, PanelView.width - 2 * PanelView.space)
                fit(story.title, 19, .semibold, room)
                fit(story.notes.joined(separator: " · "), 12, .regular, room)
            }
            let cell = (PanelView.width - 2 * PanelView.space - 4 - PanelView.last) / 4
            for minutes in Options.times + Options.earlierTimes {
                fit(Span.minutes(minutes).title, 13, .semibold, cell - 6)
            }
            fit(Span.minutes(0).title, 13, .semibold, PanelView.last - 6)
            return true
        }
        check(
            "fit", tight.isEmpty,
            tight.isEmpty ? "no text leaves the panel or its cell" : tight.sorted().joined(separator: " / "))

        let labels = inBoth {
            let titles =
                UpdateMode.allCases.map(\.title) + LidAction.allCases.map(\.title)
                + Ending.allCases.map(\.title)
                + SettingsPane.allCases.map(\.title)
                + [Span.power, .minutes(0), .minutes(30), .minutes(60)].map(\.title)
                + [PanelView.settings(), PanelView.keep(), PanelView.howLong(), PanelView.turnOff()]
            return titles.allSatisfy { hangul($0) == Language.korean }
        }
        check("language", spoken && labels, "\(Samples.all.count) states and every button in one language at a time")
    }

    @MainActor static func panel() {
        let stand = Stand { PanelView(model: $0) }
        func sweep(_ y: CGFloat) -> [MenuCommand] {
            stand.sweep(from: NSPoint(x: 20, y: y), to: NSPoint(x: PanelView.width - 1, y: y))
        }
        func top(_ height: CGFloat) -> CGFloat { height - PanelView.space - 14 }
        func press(_ name: String, _ edit: (inout MenuSnapshot) -> Void = { _ in }) -> [MenuCommand] {
            var state = Samples.named(name)
            edit(&state)
            let height = stand.show(state).height
            let last = PanelView.space + PanelView.cell / 2 + 1
            return [top(height), last + PanelView.cell + 8, last].flatMap(sweep)
        }

        func times(_ minutes: [Int] = Options.times, power: Bool = true) -> [MenuCommand] {
            (minutes + [0]).map { .on(.minutes($0)) } + (power ? [.on(.power)] : [])
        }
        stand.show(Samples.named("power"))
        RunLoop.main.run(until: .now + 0.3)
        let track = stand.color(at: NSPoint(x: PanelView.space + 8, y: PanelView.space + 14))
        let amber = track.map { $0.redComponent - $0.blueComponent > 0.4 } ?? false
        check(
            "focus", !stand.window.isKeyWindow && amber,
            "the switch keeps its colour while another window has the focus")

        let wrongRows = [
            ("off", .on(.minutes(0)), true), ("unlimited", .off, true), ("timer-off", .off, true),
            ("unlimited-battery", .off, false), ("power", .off, true), ("power-off", .on(.power), true),
            ("power-wait", .on(.minutes(0)), false), ("power-cut", .off, true), ("heat", .off, false),
        ].filter { (item: (String, MenuCommand, Bool)) in
            press(item.0) != [item.1, .settings(nil)] + times(power: item.2)
        }
        check(
            "switch", wrongRows.isEmpty,
            wrongRows.isEmpty
                ? "on, off, settings and every time in any state, only If Plugged In is blocked on battery"
                : "\(wrongRows.map { "\($0.0) \(press($0.0))" })")

        let earlier = [
            (15, [15, 60, 120, 300]), (240, [30, 60, 120, 240]), (720, [30, 60, 120, 720]), (60, Options.times),
        ]
        .filter { last, shown in
            press("off") { $0.lastTime = last } != [.on(.minutes(last)), .settings(nil)] + times(shown)
        }
        check(
            "earlier time", earlier.isEmpty, "15m, 4h and 12h from earlier versions stay until another time is chosen")

        var wrong: [String] = []
        for item in Samples.all where item.state.serviceStep != nil {
            let height = stand.show(item.state).height
            let got = stand.sweep(from: NSPoint(x: 100, y: height - 50), to: NSPoint(x: 100, y: 8), step: 8)
            let service: [MenuCommand] = item.state.serviceStep?.enabled == true ? [.service] : []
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
            wrong.isEmpty
                ? "install, reinstall and update, an older service can be turned off on battery, blocked when it can’t work"
                : wrong.joined(separator: ", "))

        let locked = press("busy") == [.settings(nil)]
        let gear = [false, true].map { found in
            var state = Samples.named("power")
            state.updateFound = found
            return sweep(top(stand.show(state).height)).filter { $0 != .off }
        }
        check(
            "safety", locked && gear == [[.settings(nil)], [.settings(.general)]],
            "nothing to choose while busy, only the gear leads to the settings")
        stand.close()
    }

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

        let update: [MenuCommand] = [.update, set { $0.updates = .never }]
        let rest: [MenuCommand] = [
            .login(false), set { $0.countdown = false }, set { $0.sounds = true }, set { $0.alerts.paused = false },
            set { $0.alerts.ending = 0 }, set { $0.alerts.heat = 0 },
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
        let lid = [chose { $0.lid = .sleep }]
        let wifi = [set { $0.wifiMinutes = 0 }]
        let idle = [set { $0.idleMinutes = 0 }]
        expect("awake", .awake, first + lid + wifi + idle)
        for (answer, more) in [(.atOnce, []), (.later, [.open(.lock)]), (.unknown, [.open(.lock)])]
            as [(ScreenLock.Answer, [MenuCommand])]
        {
            expect("lock \(answer)", .awake, first + lid + more + wifi + idle) { $0.screenLock = answer }
        }
        expect("no brightness", .awake, first + lid + wifi + idle) { $0.brightnessAvailable = false }
        expect("asleep", .awake, (first + lid + wifi).map(Self.asleep) + [.choose(sample.status.choice)]) {
            ($0.status.choice.display, $0.options.idleMinutes) = (false, 0)
        }
        var bare = sample
        (bare.status.choice.onPower, bare.status.choice.awakeClosed) = (false, false)
        expect(
            "awake bare", .awake,
            [
                chose { ($0.onPower, $0.awakeClosed) = (true, false) }, first[2],
                chose { ($0.onPower, $0.lid) = (false, .sleep) },
            ]
                + idle
        ) { $0 = bare }

        expect("safety", .safety, [chose { $0.floor = 50 }, chose { $0.closedHours = 1 }, chose { $0.heat = 55 }])
        expect("status", .status, [.export])
        expect("status busy", .status, []) { $0.busy = true }
        expect("sharing off", .status, [.export, .share(true)]) { $0.canShare = true }
        expect("sharing on", .status, [.export, .share(false)]) { ($0.canShare, $0.shares) = (true, true) }
        expect("sharing asked", .status, [.export]) { ($0.canShare, $0.preparing) = (true, true) }
        check(
            tested.rawValue, wrong.isEmpty,
            wrong.isEmpty
                ? "\(count) controls each change only their own value, and only what can’t work is blocked"
                : wrong.joined(separator: "\n\t"))

        guard tested == .awake || tested == .safety else { return }
        let moved = column(tested, SettingsView.width - 150, sample)
        func level(_ pick: (MenuCommand) -> Int?, _ range: ClosedRange<Int>, _ step: Int) -> String? {
            moved.lazy.compactMap(pick).first { range.contains($0) && $0 % step == 0 }.map {
                "\($0) (steps of \(step))"
            }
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
            "\(tested.title) " + levels.map { $0 ?? "none" }.joined(separator: ", "))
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
        let event = LogEvent(date: .now, kind: .on, title: "Turned on")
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
        let grows = heights[0] < heights[1] && heights[1] < heights[2] && heights[2] < 700
        let raw = String(repeating: "X", count: 2000)
        let line = #"{"timestamp":"2026-01-01T03:04:05.000Z","event":"system_sleep","message":"\#(raw)"}"#
        check(
            "history",
            grows && LogEvent.read(line).events.map(\.title) == ["Woke up"],
            "empty and full lists differ, \(Int(heights[2])) pt at most, raw lines stay hidden")

        let afternoon = Calendar.current.date(bySettingHour: 13, minute: 45, second: 0, of: .now) ?? .now
        let clocks = inBoth {
            let (twelve, day) = (
                SettingsView.when(afternoon, hours: .oneToTwelve),
                SettingsView.when(afternoon, hours: .zeroToTwentyThree)
            )
            return twelve.contains(tr("1:45", "오후 1:45")) && day.contains("13:45") && day.hasPrefix(tr("Today", "오늘"))
        }
        check("clock", clocks, "times follow the Mac’s 12 or 24 hour clock")

        let tall = SettingsPane.allCases.filter { pane in
            let stand = Stand { SettingsView(pane: pane, model: $0) }
            defer { stand.close() }
            return !inBoth { stand.show(sample).height < 700 }
        }
        check("height", tall.isEmpty, tall.isEmpty ? "every tab fits the smallest built-in screen" : "\(tall)")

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
            "\(SettingsPane.allCases.count) tabs in a standard settings window, ⌘Q with a Korean keyboard too")

        window.alphaValue = 0
        window.orderFrontRegardless()
        let tabs = window.contentViewController as? NSTabViewController
        let resizing = SettingsPane.allCases.indices.map { i in
            tabs?.selectedTabViewItemIndex = i
            let heights = [0, 5, 0, 5].map { minutes in
                model.state = Samples.snapshot { state in
                    state.options.idleMinutes = minutes
                    state.others = minutes == 0 ? [] : ["/Applications/A.app", "/Applications/B.app"]
                }
                RunLoop.main.run(until: .now + 0.05)
                return window.frame.height
            }
            return (heights[0] == heights[2] && heights[1] == heights[3], heights[0] != heights[1])
        }
        UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
        check(
            "resize", resizing.allSatisfy(\.0) && resizing.contains(where: \.1),
            "the open window grows and shrinks with its tab and rows")

        let panel = PanelWindow(model: model)
        panel.setFrameOrigin(NSPoint(x: -4000, y: -4000))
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
        check(
            "click outside", open == [true, false],
            "a click on the settings closes the panel, one on another window doesn’t")
    }

    @MainActor static func dialogs() {
        var (remote, waiting, timed) = (Samples.holding, Samples.named("off").status, Samples.named("timer").status)
        remote.lidClosed = true
        waiting.choice.onPower = true
        let folders = "/usr/local /usr/local/libexec"
        let command = "sudo chown root:wheel \(folders) && sudo chmod 755 \(folders)"
        let refusal =
            "0:52: execution error: lidward: install failed: \(folders) can be changed without sudo. "
            + "Repair it first: \(command) (1)"
        let words = inBoth {
            let alerts = [
                Dialogs.leaving(Samples.holding, .sleep), Dialogs.leaving(remote, .sleep),
                Dialogs.leaving(timed, .sleep), Dialogs.leaving(waiting, .sleep), Dialogs.sleeping(),
            ]
            let failures = [Dialogs.installFailed(""), Dialogs.installFailed(refusal)]
            let texts =
                alerts.flatMap { [$0.messageText, $0.informativeText] + $0.buttons.map(\.title) }
                + failures.flatMap { [$0.messageText, $0.informativeText] }
            return texts.allSatisfy { hangul($0) == Language.korean }
        }
        func text(_ status: DaemonStatus, _ ending: Ending) -> String {
            Dialogs.leaving(status, ending).informativeText
        }
        let warned =
            text(remote, .nothing).contains("sleeps right away")
            && [remote, Samples.holding].map { Dialogs.leaving($0, .nothing).buttons[0].title }
                == ["Quit and Keep On", "Turn Off and Quit"]
        let after = "when the time is up"
        let named = text(timed, .sleep).contains(after) && text(timed, .screen).contains(after)
        timed.lidClosed = true
        let quiet = [text(timed, .sleep), text(Samples.holding, .sleep), text(Samples.named("timer").status, .nothing)]
            .allSatisfy { !$0.contains(after) }
        let shown = Dialogs.installFailed(refusal).informativeText
        let repair =
            shown.hasPrefix("/usr/local, /usr/local/libexec can ") && shown.hasSuffix("\n\n" + command)
            && !Dialogs.installFailed("check external power").informativeText.contains("sudo")
        check(
            "dialogs", words && warned && named && quiet && repair,
            "7 dialogs in 2 languages, a warning and a safe default with the lid closed, what stops at the end, the repair command"
        )
    }
}
