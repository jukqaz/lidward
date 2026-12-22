import AppKit
import SwiftUI

/// The panel under the menu bar icon. A click elsewhere or Esc closes it.
final class PanelWindow: NSPanel {
    private let host: NSHostingView<PanelView>
    private let model: PanelModel
    private var monitors: [Any] = []
    private weak var button: NSStatusBarButton?
    /// The icon and its screen, in screen coordinates.
    private var origin: (icon: NSRect, screen: NSRect)?
    var onVisibilityChange: ((Bool) -> Void)?

    init(model: PanelModel) {
        self.model = model
        host = NSHostingView(rootView: PanelView(model: model))
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 1),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        contentView = host
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        title = "Lidward"
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // There is no main menu to route Command-Q through.
        guard Self.quits(event) else { return super.performKeyEquivalent(with: event) }
        model.perform(.quit)
        return true
    }

    /// Korean layouts report "ㅂ" without the Command key and "q" with it.
    static func quits(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
            && [event.characters, event.charactersIgnoringModifiers].contains { $0?.lowercased() == "q" }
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

    private func present(from button: NSStatusBarButton) {
        // VoiceOver presses the icon without a mouse event to take a window from.
        guard let bar = NSApp.windows.first(where: { $0.contentView.map(button.isDescendant) ?? false }),
            let screen = bar.screen ?? NSScreen.main
        else { return }
        self.button = button
        // The window spans the menu bar's height, the button may not.
        origin = (bar.frame, screen.frame)
        onVisibilityChange?(true)
        place()
        makeKeyAndOrderFront(nil)
        // Tab still reaches every button. Nothing looks chosen on opening.
        makeFirstResponder(nil)
        // The button clears its own highlight when this click ends.
        DispatchQueue.main.async { [weak self] in
            if self?.isVisible == true { button.highlight(true) }
        }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let outside = NSEvent.addGlobalMonitorForEvents(
            matching: clicks, handler: { [weak self] _ in self?.dismiss() })
        {
            monitors.append(outside)
        }
    }

    /// Keep the top edge under the icon when the content changes height.
    func place() {
        guard let origin else { return }
        host.layoutSubtreeIfNeeded()
        setFrame(Self.frame(size: host.fittingSize, icon: origin.icon, screen: origin.screen), display: true)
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
