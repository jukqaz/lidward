import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private let content = AppState()
    private var item: NSStatusItem?
    /// The state in the menu bar.
    private var shown: MenuSnapshot?
    private lazy var panel = PanelWindow(model: content)
    private lazy var settings = SettingsWindow(model: content)

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.busy ? .terminateCancel : .terminateNow
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let previous = Main.previous {
            let pending = BrightnessSession.pending()
            Task { @MainActor in
                await AppHandoff.wait(for: previous) { self.start(pending) }
            }
        } else {
            start()
        }
    }

    /// Opening the app again is the way in when the icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        perform(.settings(nil))
        return false
    }

    private func start(_ pending: BrightnessSession.Saved? = nil) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.item = item
        content.perform = { [weak self] in self?.perform($0) }
        panel.onVisibilityChange = { [weak self] in self?.model.panelVisible = $0 }
        settings.onPaneChange = { [weak self] in self?.model.settingsPane = $0 }
        item.button?.target = self
        item.button?.action = #selector(toggle(_:))
        // Both clicks open the panel; there is no second menu to discover.
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        model.changed = { [weak self] in self?.render($0) }
        model.start(inheriting: pending)
        // A first launch would otherwise look like nothing happened.
        if !content.state.status.installed { welcome() }
    }

    /// Opens the panel once the new icon is in the menu bar.
    private func welcome(tries: Int = 20) {
        guard let button = item?.button, !panel.isVisible else { return }
        let bar = PanelWindow.iconWindow(of: button)
        let ready = bar.map { PanelWindow.placed($0.frame, on: ($0.screen ?? .main)?.frame ?? .infinite) } ?? false
        guard !ready, tries > 0 else {
            panel.present(from: button)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.welcome(tries: tries - 1) }
    }

    private func render(_ state: MenuSnapshot) {
        guard let item, let button = item.button, shown != state || button.image == nil else { return }
        shown = state
        MenuBarIcon.show(state, in: button)
        let length = state.stay == nil ? NSStatusItem.squareLength : NSStatusItem.variableLength
        if item.length != length { item.length = length }
        // Hidden windows don't need every second.
        var same = state
        same.secondsLeft = content.state.secondsLeft
        guard model.panelVisible || model.settingsPane != nil || same != content.state else { return }
        content.state = state
        if panel.isVisible { panel.place() }
    }

    @objc private func toggle(_ button: NSStatusBarButton) { panel.toggle(from: button) }

    private func perform(_ command: MenuCommand) {
        switch command {
        case .on, .off: break
        // The rest open a window of their own.
        default: panel.dismiss()
        }
        switch command {
        case .settings(let pane): settings.present(pane)
        default: model.perform(command)
        }
    }
}

@main
enum Main {
    static let previous = AppHandoff.predecessor()

    static func main() {
        let app = NSApplication.shared
        if previous == nil && anotherInstanceIsRunning() { return }
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    static func anotherInstanceIsRunning() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .contains { $0.processIdentifier != me && !$0.isTerminated }
    }
}
