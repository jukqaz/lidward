import AppKit
import SwiftUI

extension NSHostingController {
    /// For a window that sets its own size. With limits from the content,
    /// macOS 26 doesn't let a window shrink, or updates its constraints until
    /// it gives up and crashes.
    convenience init(unconstrained view: Content) {
        self.init(rootView: view)
        sizingOptions = []
    }

    /// In whole points: a window rounds a fraction differently by position.
    var naturalSize: NSSize {
        view.layoutSubtreeIfNeeded()
        let size = sizeThatFits(in: NSSize(width: CGFloat.infinity, height: .infinity))
        return NSSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }
}

/// The panel under the menu bar icon. A click elsewhere or Esc closes it.
final class PanelWindow: NSPanel {
    private let host: NSHostingController<PanelView>
    private let model: AppState
    private var monitors: [Any] = []
    private weak var button: NSStatusBarButton?
    /// The icon and its screen, in screen coordinates.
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
        // Stationary, or it would open off the screen while the desktop is shown.
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        title = "Lidward"
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // There is no main menu to route these through.
        if Shortcut.quit.matches(event) {
            model.perform(.quit)
        } else if Shortcut.settings.matches(event) {
            model.perform(.settings(nil))
        } else {
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Whether macOS has put the icon in the menu bar. That takes a moment
    /// after launch, and doesn't happen while the bar is full.
    static func placed(_ icon: NSRect, on screen: NSRect) -> Bool { icon.maxY >= screen.maxY - 1 }

    static func iconWindow(of button: NSStatusBarButton) -> NSWindow? {
        NSApp.windows.first { $0.contentView.map(button.isDescendant) ?? false }
    }

    /// Below the icon, moved inward when it would leave the screen.
    static func frame(size: NSSize, icon: NSRect, screen: NSRect) -> NSRect {
        let inset: CGFloat = 8
        let x = min(max(icon.minX, screen.minX + inset), screen.maxX - size.width - inset)
        return NSRect(x: x, y: max(icon.minY - 6 - size.height, screen.minY), width: size.width, height: size.height)
    }

    func toggle(from button: NSStatusBarButton) {
        isVisible ? dismiss() : present(from: button)
    }

    func present(from button: NSStatusBarButton) {
        // VoiceOver presses the icon without a mouse event to take a window from.
        guard let bar = Self.iconWindow(of: button), let screen = bar.screen ?? NSScreen.main else { return }
        self.button = button
        // The window spans the menu bar's height, the button may not. An icon
        // without a place would be at the right end.
        let corner = NSRect(x: screen.frame.maxX, y: screen.visibleFrame.maxY, width: 0, height: 0)
        origin = (Self.placed(bar.frame, on: screen.frame) ? bar.frame : corner, screen.frame)
        onVisibilityChange?(true)
        place()
        makeKeyAndOrderFront(nil)
        // Tab still reaches every button. Nothing looks chosen on opening.
        makeFirstResponder(nil)
        // The button clears its own highlight when this click ends.
        DispatchQueue.main.async { [weak self] in
            if self?.isVisible == true { button.highlight(true) }
        }
        watchClicks()
    }

    func watchClicks() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let outside = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] click in
            // macOS 26 reports the icon's clicks here, too. Closed now, the icon would open it again.
            let icon = self?.button.flatMap(Self.iconWindow)?.frame ?? .zero
            if !NSMouseInRect(click.locationInWindow, icon, false) { self?.dismiss() }
        }
        if let outside { monitors.append(outside) }
        // That one hears nothing of clicks in Lidward's own windows.
        let settings = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] click in
            if click.window is SettingsWindow { self?.dismiss() }
            return click
        }
        if let settings { monitors.append(settings) }
    }

    /// Keep the top edge under the icon when the content changes height.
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
        button?.highlight(false)
        onVisibilityChange?(false)
    }
}
