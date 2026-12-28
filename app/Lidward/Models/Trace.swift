import Foundation

struct Trace<State: Equatable> {
    static var seconds: [Int] { [0, 1, 3, 5, 10, 15, 20, 30, 60, 120] }

    private var state: State?
    private var changedAt = ContinuousClock.now
    private var left: ArraySlice<Int> = []

    mutating func due(_ new: State, now: ContinuousClock.Instant = .now) -> Int? {
        if new != state {
            if state != nil { (changedAt, left) = (now, Self.seconds[...]) }
            state = new
        }
        let passed = Int(changedAt.duration(to: now) / .seconds(1))
        guard let next = left.first, passed >= next else { return nil }
        left = left.drop { $0 <= passed }
        return passed
    }
}
