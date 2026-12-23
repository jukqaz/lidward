import Foundation

// A pretend radio: no Wi-Fi is read or changed.
var failed = 0
func check(_ name: String, _ ok: Bool) {
    if !ok { failed += 1 }
    print("\(ok ? "PASS" : "FAIL")  \(name)")
}

let t = SuspendingClock.now
func at(_ seconds: Int) -> SuspendingClock.Instant { t.advanced(by: .seconds(seconds)) }
/// The seconds at which a policy asked every second starts over.
func resets(_ range: Range<Int>, needed: (Int) -> Bool = { _ in true }, connected: (Int) -> Bool) -> [Int] {
    var policy = WiFiPolicy()
    return range.filter { policy.shouldReset(needed: needed($0), connected: connected($0), now: at($0)) }
}
check("nothing to do while connected", resets(0..<4000) { _ in true }.isEmpty)
check("after 3 minutes, then every 10", resets(0..<1500) { _ in false } == [180, 780, 1380])
check("a short gap starts over", resets(0..<400) { $0 == 100 } == [281])
check("an open lid, no hold or the setting off", resets(0..<4000, needed: { _ in false }) { _ in false }.isEmpty)
check("closing the lid starts the 3 minutes", resets(0..<700, needed: { $0 >= 500 }) { _ in false } == [680])
check("flapping still waits 10 minutes", resets(0..<900) { $0 == 200 } == [180, 780])

struct Refused: Error {}
var (on, saved): (Bool?, Bool) = (true, false)
var refuse = false
var turns: [Bool] = []
func reset() -> WiFiReset {
    WiFiReset(
        .init(
            isOn: { on },
            turn: {
                // The mark is there before Wi-Fi goes off.
                if !$0 && !saved { failed += 1 }
                turns.append($0)
                if refuse { throw Refused() }
                on = $0
            }), mark: ({ saved }, { saved = $0 }))
}
check("off and on", reset().turnOff() && saved && on == false && reset().turnOn() && !saved && on == true)
(on, turns) = (false, [])
check("Wi-Fi the user turned off stays off", !reset().turnOff() && reset().turnOn() && turns.isEmpty && on == false)
on = nil
check("no Wi-Fi", !reset().turnOff() && turns.isEmpty)
(on, refuse) = (true, true)
check("macOS refuses to turn it off", !reset().turnOff() && !saved && on == true)
(on, saved) = (false, true)
check("not on yet: the mark stays", !reset().turnOn() && saved)
refuse = false
check("the next run turns it on", reset().turnOn() && !saved && on == true)

exit(failed == 0 ? 0 : 1)
