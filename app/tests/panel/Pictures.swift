import AppKit
import SwiftUI

@MainActor enum Pictures {
    private final class Still: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        @objc func hasKeyAppearance() -> Bool { true }
        @objc func hasMainAppearance() -> Bool { true }
    }

    private static func put(_ window: NSWindow) {
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
    }

    private static func settle(_ seconds: Double) { RunLoop.main.run(until: .now + seconds) }

    private static func shoot(_ window: NSWindow, _ path: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l\(window.windowNumber)", path]
        try? FileManager.default.removeItem(atPath: path)
        if (try? p.run()) != nil { p.waitUntilExit() }
        if !FileManager.default.fileExists(atPath: path) { PanelTests.check("picture", false, path) }
    }

    private struct Panels: View {
        static let shown = [
            "off", "unlimited", "timer-off", "power", "open-only", "power-off", "power-cut", "unlimited-battery",
            "heat", "install", "heat-level", "switched-off", "installing", "old", "old-paused",
        ]
        var body: some View {
            Grid(horizontalSpacing: 32, verticalSpacing: 32) {
                ForEach(0..<3) { row in
                    GridRow(alignment: .top) {
                        ForEach(Self.shown[(row * 5)..<(row * 5 + 5)], id: \.self) { PanelView(model: model($0)) }
                    }
                }
            }
            .padding(40)
            .background(LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    private static func bar() -> NSView {
        let names = [
            "off", "timer", "timer-off", "timer-closed", "unlimited", "power", "power-cut", "heat", "refused", "old",
        ]
        let rows = [NSAppearance.Name.darkAqua, .aqua].map { name in
            let row = NSStackView(
                views: names.map {
                    let button = NSButton()
                    button.isBordered = false
                    var state = Samples.named($0)
                    state.options.countdown = true
                    MenuBarIcon.show(state, in: button)
                    return button
                })
            row.spacing = 26
            row.edgeInsets = NSEdgeInsets(top: 8, left: 20, bottom: 8, right: 20)
            row.appearance = NSAppearance(named: name)
            row.wantsLayer = true
            row.layer?.backgroundColor = NSColor(white: name == .aqua ? 0.93 : 0.13, alpha: 1).cgColor
            return row
        }
        let all = NSStackView(views: rows)
        all.orientation = .vertical
        all.spacing = 0
        return all
    }

    private struct Pair: View {
        var body: some View {
            HStack(spacing: 36) {
                PanelView(model: model("off"))
                PanelView(model: model("timer-off"))
            }
            .padding(36)
            .background(LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    private static func model(_ name: String) -> AppState {
        let model = AppState()
        model.state = Samples.named(name)
        return model
    }

    private static func board(_ view: some View) -> NSWindow {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.contentView = host
        window.appearance = .lidward
        put(window)
        return window
    }

    static func save(to folder: String) {
        for (korean, language) in [(false, "en"), (true, "ko")] {
            Language.korean = korean
            var windows: [(NSWindow, String)] = []
            windows.append((board(Panels()), "panel-\(language)"))
            windows.append((board(Pair()), "readme-\(language)"))
            if !korean {
                let window = Still(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = bar()
                window.setContentSize(window.contentView?.fittingSize ?? .zero)
                put(window)
                windows.append((window, "menu-bar"))
            }
            let model = AppState()
            model.state = Samples.settings
            for (i, pane) in SettingsPane.allCases.enumerated() {
                let tabs = SettingsWindow.Tabs(model: model)
                tabs.selectedTabViewItemIndex = i
                let window = Still(contentViewController: tabs)
                window.styleMask = [.titled, .closable]
                SettingsWindow.dress(window)
                window.title = pane.title
                put(window)
                windows.append((window, "settings-\(language)-\(pane.rawValue)"))
            }
            let waits: [(String, SettingsPane, (inout MenuSnapshot) -> Void)] = [
                ("checking", .general, { ($0.updateBusy, $0.updateNote) = (true, Words.checking) }),
                (
                    "downloading", .general,
                    {
                        ($0.updateBusy, $0.updatePercent) = (true, 62)
                        $0.updateNote = tr("Downloading 0.18.0, 62%", "0.18.0 받는 중, 62%")
                    }
                ),
                ("loading", .status, { $0.recent = nil }), ("exporting", .status, { $0.exporting = true }),
                ("sharing", .status, { ($0.canShare, $0.shares) = (true, true) }),
                ("empty", .status, { ($0.others, $0.recent) = ([], .init(events: [], complete: true)) }),
                ("unread", .status, { ($0.others, $0.recent) = (nil, .init(events: [], complete: false)) }),
                ("old", .awake, { $0.status.version = "0.10.1" }),
                (
                    "installing", .safety,
                    { ($0.status.version, $0.busy, $0.installing) = ("0.10.1", true, true) }
                ),
            ]
            for (name, pane, edit) in waits {
                let state = AppState()
                state.state = Samples.settings
                edit(&state.state)
                windows.append(
                    (
                        board(
                            SettingsView(pane: pane, model: state).background(Color(nsColor: .windowBackgroundColor))),
                        "wait-\(language)-\(name)"
                    ))
            }
            let asking = Dialogs.sharing([
                #"{"app":"lidward","event":"wifi","level":"warn","msg":"turning it on failed","time":"2026-12-31T05:30:51.145Z"}"#
            ])
            asking.layout()
            let paper = Still(
                contentRect: asking.window.frame, styleMask: .borderless, backing: .buffered, defer: false)
            paper.contentView = asking.window.contentView
            paper.appearance = .lidward
            put(paper)
            windows.append((paper, "sharing-\(language)"))
            settle(0.5)
            for (window, name) in windows { shoot(window, "\(folder)/\(name).png") }
            for (window, _) in windows { window.orderOut(nil) }
        }
        Language.korean = false
    }
}
