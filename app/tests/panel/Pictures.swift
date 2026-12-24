// Pictures for review: the real panel and settings window, with real glass.
import AppKit
import SwiftUI

@MainActor enum Pictures {
    /// Looks active without taking the keyboard, and sits behind the desktop
    /// picture where nobody sees it.
    private final class Still: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        @objc func hasKeyAppearance() -> Bool { true }
        @objc func hasMainAppearance() -> Bool { true }

        func put() {
            isReleasedWhenClosed = false
            level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            ignoresMouseEvents = true
            orderFrontRegardless()
        }
    }

    private static func settle(_ seconds: Double) { RunLoop.main.run(until: .now + seconds) }

    private static func shoot(_ window: NSWindow, _ path: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l\(window.windowNumber)", path]
        try? p.run()
        p.waitUntilExit()
    }

    private struct Panels: View {
        static let shown = [
            "off", "unlimited", "timer-off", "power", "open-only", "power-off", "power-cut", "unlimited-battery",
            "heat", "install", "heat-level", "heat-macos", "refused", "old", "old-battery",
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

    /// The menu bar item as the app fills it, on dark and light.
    private static func bar() -> NSView {
        let names = ["off", "timer", "timer-off", "timer-closed", "unlimited", "power", "power-cut", "heat", "refused"]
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

    /// On and off, for the README (docs/images, as JPEG).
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
        let window = Still(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.contentView = host
        window.appearance = .lidward
        window.put()
        return window
    }

    static func save(to folder: String) {
        for (korean, language) in [(true, "ko"), (false, "en")] {
            Language.korean = korean
            var windows: [(NSWindow, String)] = []
            windows.append((board(Panels()), "panel-\(language)"))
            windows.append((board(Pair()), "readme-\(language)"))
            if language == "ko" {
                let window = Still(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = bar()
                window.setContentSize(window.contentView?.fittingSize ?? .zero)
                window.put()
                windows.append((window, "menu-bar"))
            }
            let model = AppState()
            model.state = Samples.settings
            for (i, pane) in SettingsPane.allCases.enumerated() {
                let tabs = SettingsWindow.Tabs(model: model)
                tabs.selectedTabViewItemIndex = i
                let window = Still(contentViewController: tabs)
                window.styleMask = [.titled, .closable]
                window.toolbarStyle = .preference
                window.title = pane.title
                window.appearance = .lidward
                window.put()
                windows.append((window, "settings-\(language)-\(pane.rawValue)"))
            }
            settle(1.5)
            for (window, name) in windows { shoot(window, "\(folder)/\(name).png") }
            for (window, _) in windows { window.orderOut(nil) }
        }
        Language.korean = true
    }
}
