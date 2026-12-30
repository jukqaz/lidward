import AppKit
import SwiftUI

extension NSHostingController {
    convenience init(unconstrained view: Content) {
        self.init(rootView: view)
        sizingOptions = []
    }

    var naturalSize: NSSize {
        view.layoutSubtreeIfNeeded()
        let size = sizeThatFits(in: NSSize(width: CGFloat.infinity, height: .infinity))
        return NSSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }
}

final class PanelWindow: NSPanel {
    private let host: NSHostingController<PanelView>
    private let model: AppState
    private var monitors: [Any] = []
    private weak var button: NSStatusBarButton?
    private var origin: (icon: NSRect, screen: NSRect)?
    var onVisibilityChange: ((Bool) -> Void)?

    init(model: AppState) {
        self.model = model
        host = NSHostingController(unconstrained: PanelView(model: model))
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 1),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        contentView = host.view
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        appearance = .lidward
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        title = "Lidward"
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Shortcut.quit.matches(event) {
            model.perform(.quit)
        } else if Shortcut.settings.matches(event) {
            model.perform(.settings(nil))
        } else {
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    static func placed(_ icon: NSRect, on screen: NSRect) -> Bool { icon.maxY >= screen.maxY - 1 }

    static func iconWindow(of button: NSStatusBarButton) -> NSWindow? {
        NSApp.windows.first { $0.contentView.map(button.isDescendant) ?? false }
    }

    static func frame(size: NSSize, icon: NSRect, screen: NSRect) -> NSRect {
        let inset: CGFloat = 8
        let x = min(max(icon.minX, screen.minX + inset), screen.maxX - size.width - inset)
        return NSRect(x: x, y: max(icon.minY - 6 - size.height, screen.minY), width: size.width, height: size.height)
    }

    func toggle(from button: NSStatusBarButton) {
        isVisible ? dismiss() : present(from: button)
    }

    func present(from button: NSStatusBarButton) {
        guard let bar = Self.iconWindow(of: button), let screen = bar.screen ?? NSScreen.main else { return }
        self.button = button
        let corner = NSRect(x: screen.frame.maxX, y: screen.visibleFrame.maxY, width: 0, height: 0)
        origin = (Self.placed(bar.frame, on: screen.frame) ? bar.frame : corner, screen.frame)
        model.panelOpen = true
        onVisibilityChange?(true)
        place()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(nil)
        if #unavailable(macOS 27) {
            DispatchQueue.main.async { [weak self] in
                if self?.isVisible == true { button.highlight(true) }
            }
        }
        watchClicks()
    }

    func watchClicks() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let outside = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] click in
            guard let self, !model.state.installing else { return }
            let icon = button.flatMap(Self.iconWindow)?.frame ?? .zero
            if !NSMouseInRect(click.locationInWindow, icon, false) { dismiss() }
        }
        if let outside { monitors.append(outside) }
        let settings = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] click in
            if click.window is SettingsWindow { self?.dismiss() }
            return click
        }
        if let settings { monitors.append(settings) }
    }

    func place() {
        guard let origin else { return }
        let place = Self.frame(size: host.naturalSize, icon: origin.icon, screen: origin.screen)
        guard place != frame else { return }
        setFrame(place, display: true)
        invalidateShadow()
    }

    func dismiss() {
        guard isVisible else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        orderOut(nil)
        model.panelOpen = false
        button?.highlight(false)
        onVisibilityChange?(false)
    }
}
