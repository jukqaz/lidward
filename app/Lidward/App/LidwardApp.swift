import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var item: NSStatusItem?
    private let content = PanelModel()
    private lazy var panel = PanelWindow(model: content)
    private lazy var menus = PanelMenus { [weak self] in self?.choose($0) }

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

    private func start(_ pending: BrightnessSession.Saved? = nil) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.item = item
        content.perform = { [weak self] in self?.choose($0) }
        content.open = { [weak self] list, anchor in
            guard let menu = self?.menus.menu(list) else { return }
            // A row shows its value on the right, so its menu opens there.
            let x = max(0, anchor.bounds.width - menu.size.width)
            menu.popUp(positioning: nil, at: NSPoint(x: x, y: -4), in: anchor)
        }
        panel.onVisibilityChange = { [weak self] visible in
            if visible { self?.model.refresh(force: true) }
            self?.model.menuVisibilityChanged(visible)
        }
        menus.onHistoryOpen = { [weak self] in self?.model.loadActivity() }
        item.button?.target = self
        item.button?.action = #selector(toggle(_:))
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        model.changed = { [weak self] in self?.render($0) }
        model.start(inheriting: pending)
    }

    private func render(_ state: MenuSnapshot) {
        guard content.state != state || item?.button?.image == nil else { return }
        content.state = state
        menus.render(state)
        item?.button?.image = MenuBarIcon.image(state.glyph)
        item?.button?.toolTip = "\(state.status.title) · \(state.status.summary)"
        item?.button?.setAccessibilityLabel("Lidward, \(state.status.title)")
        if panel.isVisible { panel.place() }
    }

    @objc private func toggle(_ button: NSStatusBarButton) { panel.toggle(from: button) }

    private func choose(_ command: MenuCommand) {
        switch command {
        // These stay in the panel. The rest open a window of their own.
        case .power, .battery, .floor, .idle, .login, .automatic: break
        default: panel.dismiss()
        }
        model.perform(command)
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
