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
            "auto", "auto-battery", "timer", "always-battery", "off", "heat", "limit", "other", "install",
            "old-battery",
        ]
        var body: some View {
            Grid(horizontalSpacing: 32, verticalSpacing: 32) {
                ForEach(0..<2) { row in
                    GridRow(alignment: .top) {
                        ForEach(Self.shown[(row * 5)..<(row * 5 + 5)], id: \.self) { PanelView(model: model($0)) }
                    }
                }
            }
            .padding(40)
            .background(LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    /// On and off, for the README (docs/images).
    private struct Pair: View {
        var body: some View {
            HStack(spacing: 36) {
                PanelView(model: model("auto"))
                PanelView(model: model("off"))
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

    private static func board(_ view: some View, _ look: NSAppearance.Name) -> NSWindow {
        let host = NSHostingView(rootView: view)
        let window = Still(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: look)
        window.put()
        return window
    }

    static func save(to folder: String) {
        for (korean, language) in [(true, "ko"), (false, "en")] {
            Language.korean = korean
            var windows: [(NSWindow, String)] = []
            for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
                windows.append((board(Panels(), look), "panel-\(language)-\(name)"))
            }
            windows.append((board(Pair(), .aqua), "readme-\(language)"))
            let model = AppState()
            model.state = Samples.settings
            for (i, pane) in SettingsPane.allCases.enumerated() {
                let tabs = SettingsWindow.Tabs(model: model)
                tabs.selectedTabViewItemIndex = i
                let window = Still(contentViewController: tabs)
                window.styleMask = [.titled, .closable]
                window.toolbarStyle = .preference
                window.title = pane.title
                window.appearance = NSAppearance(named: pane == .screen ? .darkAqua : .aqua)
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
