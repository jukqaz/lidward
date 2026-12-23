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
func resets(
    _ range: Range<Int>, after minutes: Int = 3, needed: (Int) -> Bool = { _ in true }, connected: (Int) -> Bool
) -> [Int] {
    var policy = WiFiPolicy()
    return range.filter {
        policy.shouldReset(after: minutes, needed: needed($0), connected: connected($0), now: at($0))
    }
}
check("nothing to do while connected", resets(0..<4000) { _ in true }.isEmpty)
check("after 3 minutes, then every 10", resets(0..<1500) { _ in false } == [180, 780, 1380])
check("after the chosen time", resets(0..<700, after: 1) { _ in false } == [60, 660])
check("a short gap starts over", resets(0..<400) { $0 == 100 } == [281])
check("an open lid, no hold or the setting off", resets(0..<4000, needed: { _ in false }) { _ in false }.isEmpty)
check("closing the lid starts the 3 minutes", resets(0..<700, needed: { $0 >= 500 }) { _ in false } == [680])
check("flapping still waits 10 minutes", resets(0..<900) { $0 == 200 } == [180, 780])

struct Refused: Error {}
var (on, saved): (Bool?, Date?) = (true, nil)
/// Whether macOS reports an error, and whether it still obeys.
var (refuse, obey) = (false, true)
var turns: [Bool] = []
let wifi = WiFiReset(
    .init(
        isOn: { on },
        turn: {
            // The mark is there before Wi-Fi goes off.
            if !$0 && saved == nil { failed += 1 }
            turns.append($0)
            if obey { on = $0 }
            if refuse { throw Refused() }
        }), mark: ({ saved }, { saved = $0 }))
wifi.turnOff()
check("off", on == false && saved != nil)
check("and on", wifi.turnOn() && saved == nil && on == true)
(on, turns) = (false, [])
wifi.turnOff()
check("Wi-Fi the user turned off stays off", wifi.turnOn() && turns.isEmpty && on == false)
on = nil
wifi.turnOff()
check("no Wi-Fi", wifi.turnOn() && turns.isEmpty)
(on, refuse, obey) = (true, true, false)
wifi.turnOff()
check("macOS refuses to turn it off", wifi.turnOn() && saved == nil && on == true)
obey = true
wifi.turnOff()
check("off in spite of an error", on == false && saved != nil)
obey = false
check("not on yet: the mark stays", !wifi.turnOn() && saved != nil)
(refuse, obey) = (false, true)
check("the next run turns it on", wifi.turnOn() && saved == nil && on == true)
wifi.turnOff()
check(
    "even if the Mac slept for hours in between", wifi.turnOn(now: Date(timeIntervalSinceNow: 2 * 3600)) && on == true)
(on, saved, turns) = (false, Date(timeIntervalSinceNow: -2 * 3600), [])
check("an old mark is not a reason to turn it on", wifi.turnOn() && saved == nil && on == false && turns.isEmpty)

exit(failed == 0 ? 0 : 1)
