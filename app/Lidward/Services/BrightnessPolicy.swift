import Foundation

/// What to do with the built-in panel's brightness on one tick. Pure, so the
/// rules can be tested without a panel (`app/tests/brightness-policy`).
///
/// Rules:
/// - Dim only while the daemon holds the display awake, and only a panel that
///   is visibly lit. A panel that is already dark (macOS, a remote tool's
///   screen blanking, the user) is left alone and never "restored" by us.
/// - Never turn the display off: that would lock the screen.
/// - The first confirmed closed report is sufficient to dim.
/// - Opening the lid counts as activity for the idle timer.
/// - An idle dim stops at the level the user chose and never brightens. A
///   closed lid always means 0. Input after an idle dim returns the level
///   from before it, whatever the panel shows by then.
/// - A brightness adjustment with the lid closed changes the value to
///   restore, never the target of 0 while the lid stays closed.
enum BrightnessPolicy {
    /// Just after closing, input from before the dim is not evidence of
    /// an adjustment. macOS can briefly relight the panel itself.
    static let lidRelight: TimeInterval = 10
    /// Session input is a hint. It cannot identify the cause of a rise.
    static let userInput: TimeInterval = 30
    /// Brightness above this counts as "visibly lit".
    static let lit: Float = 0.02

    /// Allow for rounding, but never accept a dark read-back as a restore.
    static func matches(_ a: Float, _ b: Float) -> Bool {
        abs(a - b) <= 0.01 + Float.ulpOfOne
    }

    enum Restoration: Equatable {
        case done
        /// The wrong value observed immediately after our write. A different
        /// visible level on the next attempt belongs to the person at the Mac.
        case retry(Float?)
    }

    /// Retry one unreadable echo while it can still identify our own write.
    static func readBack(_ read: () -> Float?) -> Float? {
        for _ in 0..<2 {
            if let value = read(), (0...1).contains(value) { return value }
        }
        return nil
    }

    static func finishRestore(
        read: () -> Float?, saved: Float, idle: Bool = false, idleLevel: Float? = nil, beforeAdjustment: Float? = nil,
        retrying: Float? = nil, interrupted: ClosedRange<Float>? = nil,
        willWrite: (Float) -> Void = { _ in }, write: (Float) -> Bool
    ) -> Restoration {
        guard let current = read(), (0...1).contains(current) else { return .retry(retrying) }
        guard saved > lit, saved <= 1 else { return current > lit ? .done : .retry(nil) }
        // macOS can restore the pre-close value before the first open tick.
        // A different lit value may be a newer choice at the keyboard.
        if current > lit {
            if matches(current, saved) { return .done }
            if idle {
                guard current < saved else { return .done }
            } else {
                let oldLevel = beforeAdjustment.map { matches(current, $0) } ?? false
                let ours = [retrying, idleLevel].contains { $0.map { matches(current, $0) } ?? false }
                guard oldLevel || ours || interrupted?.contains(current) == true else { return .done }
            }
        }
        // A rejected write can still leave the panel partially changed.
        willWrite(current)
        _ = write(saved)
        guard let after = readBack(read) else { return .retry(nil) }
        return after > lit && matches(after, saved) ? .done : .retry(after)
    }

    /// An unreported remote change is indistinguishable from auto-brightness.
    /// Use it only after a stable zero and never over a choice with input.
    enum ClosedPanel {
        case settling, dark, adjustedWithInput
    }

    struct Inputs {
        var holding: Bool
        var displayHeld: Bool
        var lidClosed: Bool?
        var dimOnLidClose: Bool
        /// 0 = off.
        var idleDimMinutes: Int
        /// How far an idle dim goes.
        var idleFloor: Float = 0
        /// The level of our idle dim, also after the lid closed on it.
        var idleLevel: Float?
        /// Seconds since the lid reading last changed.
        var lidAge: TimeInterval
        /// Session idle time. A remote client may or may not reset it.
        var inputIdle: TimeInterval
        var dimmedByUs: Bool
        var dimmedForLid = true
        /// Only available for an idle dim on a last-known open panel.
        var idleDimAge: TimeInterval?
        var retryIdleRestore = false
        var closedPanel: ClosedPanel = .settling
        /// Current brightness; nil when the panel can't be read.
        var brightness: Float?
    }

    enum Action: Equatable {
        case none
        /// Save the current value and set 0, or the idle level.
        case dim(reason: String)
        /// Return to 0, optionally remembering an adjustment for reopening.
        case redim(restore: Float?)
        case restore(reason: String)
    }

    /// Anything brighter than this still has to be dimmed.
    static func idleLimit(_ i: Inputs) -> Float {
        i.idleFloor > lit ? i.idleFloor + 0.01 + Float.ulpOfOne : lit
    }

    static func wantsLid(_ i: Inputs) -> Bool {
        i.dimOnLidClose && i.lidClosed == true
    }

    static func inputAfterClose(_ i: Inputs) -> Bool {
        i.inputIdle >= 0 && i.inputIdle < min(i.lidAge, userInput)
    }

    /// Whether the panel should be dark now.
    static func wants(_ i: Inputs) -> Bool {
        let idle = min(i.lidAge, i.inputIdle)
        let wantIdle = i.lidClosed == false && i.idleDimMinutes > 0 && idle >= Double(i.idleDimMinutes) * 60
        return i.holding && i.displayHeld && (wantsLid(i) || wantIdle)
    }

    static func decide(_ i: Inputs) -> Action {
        let held = i.holding && i.displayHeld
        guard wants(i) else {
            if i.dimmedByUs && !held { return .restore(reason: "hold ended") }
            // A missing sensor sample is not an open lid.
            guard let closed = i.lidClosed else {
                guard i.dimmedByUs else { return .none }
                let disabled = i.dimmedForLid ? !i.dimOnLidClose : i.idleDimMinutes == 0
                if disabled { return .restore(reason: "dimming off") }
                if !i.dimmedForLid && i.retryIdleRestore { return .restore(reason: "retry idle restore") }
                if !i.dimmedForLid, let age = i.idleDimAge, i.inputIdle >= 0, i.inputIdle <= age,
                    i.inputIdle < Double(i.idleDimMinutes) * 60
                {
                    return .restore(reason: "input after idle dim")
                }
                return .none
            }
            if i.dimmedByUs && !(closed && i.dimOnLidClose) {
                return .restore(reason: closed ? "dimming off" : "input or lid opened")
            }
            return .none
        }
        guard let v = i.brightness, (0...1).contains(v) else { return .none }
        if !i.dimmedByUs {
            if wantsLid(i) { return v > lit ? .dim(reason: "lid closed") : .none }
            return v > idleLimit(i) ? .dim(reason: "idle") : .none
        }
        guard wantsLid(i) else { return v > idleLimit(i) ? .redim(restore: nil) : .none }
        // The lid closed on an idle dim. That level is ours, not a new choice.
        if let level = i.idleLevel, matches(v, level) { return .redim(restore: nil) }
        guard v > lit else { return v > 0 ? .redim(restore: nil) : .none }
        // During the transition, only count input after the initial dim.
        let settled =
            i.closedPanel == .dark
            || (i.closedPanel == .settling && i.lidAge >= lidRelight && i.inputIdle >= 0 && i.inputIdle < userInput)
        return .redim(restore: inputAfterClose(i) || settled ? v : nil)
    }
}
