import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var item: NSStatusItem?
    private lazy var controller = StatusMenu { [weak self] in self?.model.perform($0) }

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
        controller.onUpdate = { [weak self] in self?.model.refresh(force: true) }
        controller.onVisibilityChange = { [weak self] in self?.model.menuVisibilityChanged($0) }
        controller.onHistoryOpen = { [weak self] in self?.model.loadActivity() }
        model.changed = { [weak self] state in
            guard let self, self.controller.render(state) else { return }
            self.item?.button?.image = MenuBarIcon.image(state.glyph)
            self.item?.button?.toolTip = "\(state.title) · \(state.status.summary)"
        }
        model.start(inheriting: pending)
        item.menu = controller.menu
    }
}

@main
enum Main {
    static let previous = AppHandoff.predecessor()

    static func main() {
        let app = NSApplication.shared
        if previous == nil && anotherInstanceIsRunning() { return }
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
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
