import AppKit
import SwiftUI

/// A standard settings window: a toolbar switches panes, the title names the
/// pane, and the last pane comes back next time.
final class SettingsWindow: NSWindow, NSWindowDelegate {
    private static let lastPane = "settingsPane"
    private let model: AppState
    private let tabs: Tabs
    /// The visible pane, or `nil` when the window closes.
    var onPaneChange: ((SettingsPane?) -> Void)?

    init(model: AppState) {
        self.model = model
        tabs = Tabs(model: model)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: SettingsView.width, height: 300), styleMask: [.titled, .closable],
            backing: .buffered, defer: true)
        contentViewController = tabs
        Self.dress(self)
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        delegate = self
        tabs.onChange = { [weak self] pane in
            guard let self else { return }
            title = pane.title
            // Building the window also selects a pane.
            guard isVisible else { return }
            UserDefaults.standard.set(pane.rawValue, forKey: Self.lastPane)
            onPaneChange?(pane)
        }
        let last = UserDefaults.standard.string(forKey: Self.lastPane).flatMap(SettingsPane.init)
        tabs.selectedTabViewItemIndex = last.flatMap(SettingsPane.allCases.firstIndex) ?? 0
        title = tabs.pane.title
        center()
    }

    /// Dark, with one colour from the title bar to the bottom.
    static func dress(_ window: NSWindow) {
        window.toolbarStyle = .preference
        window.appearance = .lidward
        window.backgroundColor = NSColor(Palette.window)
        window.titlebarAppearsTransparent = true
    }

    func present(_ pane: SettingsPane? = nil) {
        pane.flatMap(SettingsPane.allCases.firstIndex).map { tabs.selectedTabViewItemIndex = $0 }
        // First, so that it opens with the latest state.
        onPaneChange?(tabs.pane)
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { onPaneChange?(nil) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // A menu bar app has no main menu to route these through.
        if Shortcut.quit.matches(event) {
            model.perform(.quit)
        } else if Shortcut.close.matches(event) {
            performClose(nil)
        } else {
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    final class Tabs: NSTabViewController {
        var onChange: ((SettingsPane) -> Void)?
        var pane: SettingsPane { SettingsPane.allCases[max(0, selectedTabViewItemIndex)] }

        init(model: AppState) {
            super.init(nibName: nil, bundle: nil)
            tabStyle = .toolbar
            for pane in SettingsPane.allCases {
                let host = NSHostingController(rootView: SettingsView(pane: pane, model: model))
                host.sizingOptions = .preferredContentSize
                host.title = pane.title
                let item = NSTabViewItem(viewController: host)
                item.label = pane.title
                item.image = pane.icon
                addTabViewItem(item)
            }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { nil }

        override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
            super.tabView(tabView, didSelect: tabViewItem)
            onChange?(pane)
        }
    }
}

/// Korean layouts report "ㅂ" without the Command key and "q" with it.
enum Shortcut: String {
    case quit = "q"
    case close = "w"
    case settings = ","

    func matches(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
            && [event.characters, event.charactersIgnoringModifiers].contains { $0?.lowercased() == rawValue }
    }
}
