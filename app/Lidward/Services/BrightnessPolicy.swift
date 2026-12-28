import Foundation

enum BrightnessPolicy {
    static let lidRelight: TimeInterval = 10
    static let userInput: TimeInterval = 30
    static let lit: Float = 0.02

    static func matches(_ a: Float, _ b: Float) -> Bool {
        abs(a - b) <= 0.01 + Float.ulpOfOne
    }

    enum Restoration: Equatable {
        case done
        case retry(Float?)
    }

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
        willWrite(current)
        _ = write(saved)
        guard let after = readBack(read) else { return .retry(nil) }
        return after > lit && matches(after, saved) ? .done : .retry(after)
    }

    enum ClosedPanel {
        case settling, dark, adjustedWithInput
    }

    struct Inputs {
        var holding: Bool
        var displayHeld: Bool
        var lidClosed: Bool?
        var idleDimMinutes: Int
        var idleFloor: Float = 0
        var idleLevel: Float?
        var lidAge: TimeInterval
        var inputIdle: TimeInterval
        var dimmedByUs: Bool
        var dimmedForLid = true
        var idleDimAge: TimeInterval?
        var retryIdleRestore = false
        var closedPanel: ClosedPanel = .settling
        var brightness: Float?
    }

    enum Action: Equatable {
        case none
        case dim(reason: String)
        case redim(restore: Float?)
        case restore(reason: String)
    }

    static func idleLimit(_ i: Inputs) -> Float {
        i.idleFloor > lit ? i.idleFloor + 0.01 + Float.ulpOfOne : lit
    }

    static func wantsLid(_ i: Inputs) -> Bool { i.lidClosed == true }

    static func inputAfterClose(_ i: Inputs) -> Bool {
        i.inputIdle >= 0 && i.inputIdle < min(i.lidAge, userInput)
    }

    static func wants(_ i: Inputs) -> Bool {
        let idle = min(i.lidAge, i.inputIdle)
        let wantIdle = i.lidClosed == false && i.idleDimMinutes > 0 && idle >= Double(i.idleDimMinutes) * 60
        return i.holding && i.displayHeld && (wantsLid(i) || wantIdle)
    }

    static func decide(_ i: Inputs) -> Action {
        let held = i.holding && i.displayHeld
        guard wants(i) else {
            if i.dimmedByUs && !held { return .restore(reason: "hold ended") }
            guard let closed = i.lidClosed else {
                guard i.dimmedByUs else { return .none }
                if !i.dimmedForLid && i.idleDimMinutes == 0 { return .restore(reason: "dimming off") }
                if !i.dimmedForLid && i.retryIdleRestore { return .restore(reason: "retry idle restore") }
                if !i.dimmedForLid, let age = i.idleDimAge, i.inputIdle >= 0, i.inputIdle <= age,
                    i.inputIdle < Double(i.idleDimMinutes) * 60
                {
                    return .restore(reason: "input after idle dim")
                }
                return .none
            }
            if i.dimmedByUs && !closed { return .restore(reason: "input or lid opened") }
            return .none
        }
        guard let v = i.brightness, (0...1).contains(v) else { return .none }
        if !i.dimmedByUs {
            if wantsLid(i) { return v > lit ? .dim(reason: "lid closed") : .none }
            return v > idleLimit(i) ? .dim(reason: "idle") : .none
        }
        guard wantsLid(i) else { return v > idleLimit(i) ? .redim(restore: nil) : .none }
        guard v > lit else { return v > 0 ? .redim(restore: nil) : .none }
        if let level = i.idleLevel, matches(v, level) { return .redim(restore: nil) }
        let settled =
            i.closedPanel == .dark
            || (i.closedPanel == .settling && i.lidAge >= lidRelight && i.inputIdle >= 0 && i.inputIdle < userInput)
        return .redim(restore: inputAfterClose(i) || settled ? v : nil)
    }
}
