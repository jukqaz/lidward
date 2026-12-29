import Foundation

enum BrightnessPolicy {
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
        read: () -> Float?, saved: Float, idle: Bool = false, idleLevel: Float? = nil, retrying: Float? = nil,
        interrupted: ClosedRange<Float>? = nil,
        willWrite: (Float) -> Void = { _ in }, write: (Float) -> Bool
    ) -> Restoration {
        guard let current = read(), (0...1).contains(current) else { return .retry(retrying) }
        if current > lit {
            if matches(current, saved) { return .done }
            if idle {
                guard current < saved else { return .done }
            } else {
                let ours = [retrying, idleLevel].contains { $0.map { matches(current, $0) } ?? false }
                guard ours || interrupted?.contains(current) == true else { return .done }
            }
        }
        willWrite(current)
        _ = write(saved)
        guard let after = readBack(read) else { return .retry(nil) }
        return after > lit && matches(after, saved) ? .done : .retry(after)
    }

    struct Inputs {
        var holding: Bool
        var displayHeld: Bool
        var lidClosed: Bool
        var idleDimMinutes: Int
        var idleFloor: Float = 0
        var lidAge: TimeInterval
        var inputIdle: TimeInterval
        var dimmedByUs: Bool
        var brightness: Float?
    }

    enum Action: Equatable {
        case none
        case dim(reason: String)
        case redim
        case restore(reason: String)
    }

    static func idleLimit(_ i: Inputs) -> Float {
        i.idleFloor > lit ? i.idleFloor + 0.01 + Float.ulpOfOne : lit
    }

    static func wants(_ i: Inputs) -> Bool {
        let idle = min(i.lidAge, i.inputIdle)
        let wantIdle = !i.lidClosed && i.idleDimMinutes > 0 && idle >= Double(i.idleDimMinutes) * 60
        return i.holding && i.displayHeld && (i.lidClosed || wantIdle)
    }

    static func decide(_ i: Inputs) -> Action {
        let held = i.holding && i.displayHeld
        guard wants(i) else {
            if i.dimmedByUs && !held { return .restore(reason: "hold ended") }
            if i.dimmedByUs && !i.lidClosed { return .restore(reason: "input or lid opened") }
            return .none
        }
        guard let v = i.brightness, (0...1).contains(v) else { return .none }
        if !i.dimmedByUs {
            if i.lidClosed { return v > lit ? .dim(reason: "lid closed") : .none }
            return v > idleLimit(i) ? .dim(reason: "idle") : .none
        }
        return v > (i.lidClosed ? 0 : idleLimit(i)) ? .redim : .none
    }
}
