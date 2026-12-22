// Scenario tests for BrightnessPolicy. Run with app/tests/run.sh.
import Foundation

typealias P = BrightnessPolicy
var failed = 0

func base(_ f: (inout P.Inputs) -> Void = { _ in }) -> P.Inputs {
    var i = P.Inputs(
        holding: true, displayHeld: true, lidClosed: false, dimOnLidClose: true,
        idleDimMinutes: 5, lidAge: 3600, inputIdle: 1, dimmedByUs: false,
        brightness: 0.5)
    f(&i)
    return i
}

func check(_ name: String, _ i: P.Inputs, _ want: P.Action) {
    let got = P.decide(i)
    if got == want {
        print("ok   \(name)")
    } else {
        failed += 1
        print("FAIL \(name): got \(got), want \(want)")
    }
}

check(
    "out of range brightness must not be saved",
    base {
        $0.lidClosed = true
        $0.brightness = 1.1
    }, .none)
check(
    "unbounded panel sample must not be saved",
    base {
        $0.lidClosed = true
        $0.brightness = .infinity
    }, .none)

check(
    "a corrupt idle delay cannot overflow",
    base {
        $0.inputIdle = 5000
        $0.idleDimMinutes = .max
    }, .none)

// Lid closing
check(
    "first closed sample: dim immediately without an idle timer",
    base {
        $0.lidClosed = true
        $0.lidAge = 0
        $0.idleDimMinutes = 0
    }, .dim(reason: "lid closed"))
check(
    "lid closed, panel already dark: leave it",
    base {
        $0.lidClosed = true
        $0.brightness = 0
    }, .none)
check(
    "lid closed, panel unreadable: nothing",
    base {
        $0.lidClosed = true
        $0.brightness = nil
    }, .none)
check(
    "lid closed, dimming off: nothing",
    base {
        $0.lidClosed = true
        $0.dimOnLidClose = false
    }, .none)
check(
    "lid closed, display not held: nothing",
    base {
        $0.lidClosed = true
        $0.displayHeld = false
    }, .none)
check(
    "lid closed, not holding: nothing",
    base {
        $0.lidClosed = true
        $0.holding = false
    }, .none)

var uncertain = base {
    $0.lidClosed = nil
    $0.inputIdle = 3600
}
check("missing lid reading is not an idle open panel", uncertain, .none)
uncertain.dimmedByUs = true
uncertain.brightness = 0
check("one missing lid sample does not restore a dim", uncertain, .none)
uncertain.idleDimAge = 1
uncertain.inputIdle = 0
check("remote input must not light a lid-dimmed panel", uncertain, .none)
uncertain.dimmedForLid = false
check("fresh input can release an idle dim during lid loss", uncertain, .restore(reason: "input after idle dim"))
for invalid in [Double.nan, .infinity, -1, 2] {
    uncertain.inputIdle = invalid
    check("stale or invalid input with an unknown lid: \(invalid)", uncertain, .none)
}
uncertain.dimmedForLid = true
uncertain.dimOnLidClose = false
check(
    "disabling lid dimming releases it even with no sensor reading",
    uncertain, .restore(reason: "dimming off"))
uncertain.dimOnLidClose = true
uncertain.dimmedForLid = false
uncertain.idleDimMinutes = 0
check(
    "turning off idle dimming also works with a missing lid sample",
    uncertain, .restore(reason: "dimming off"))
uncertain.idleDimMinutes = 5
uncertain.holding = false
check("hold ended with no lid reading: restore", uncertain, .restore(reason: "hold ended"))
uncertain.holding = true
uncertain.lidClosed = false
uncertain.lidAge = 0
check("lid reading recovered open: restore our dim", uncertain, .restore(reason: "input or lid opened"))

// While we own the dim with the lid closed
let owned = base {
    $0.lidClosed = true
    $0.dimmedByUs = true
    $0.brightness = 0
}
check("owned and dark: nothing", owned, .none)
check(
    "relit right after the lid change: dim again",
    base {
        $0.lidClosed = true
        $0.dimmedByUs = true
        $0.lidAge = 1
        $0.inputIdle = 2
    }, .redim(restore: nil))
check(
    "relit with nobody at the keys (auto-brightness): dim again",
    base {
        $0.lidClosed = true
        $0.dimmedByUs = true
        $0.inputIdle = 120
    }, .redim(restore: nil))
check(
    "a closed-lid adjustment updates the restore value without releasing the dim",
    base {
        $0.lidClosed = true
        $0.dimmedByUs = true
        $0.inputIdle = 2
    }, .redim(restore: 0.5))

// A remote session can send the same events as a local keyboard. Vary the
// observable input clock, not an assumed presence or connection flag.
var session = owned
session.inputIdle = 0
check("closed: local external keyboard or remote input alone stays dark", session, .none)
session.brightness = 0.16
session.lidAge = 9
check("closed: input after dimming counts even in the first ten seconds", session, .redim(restore: 0.16))
session.lidAge = 10
session.inputIdle = 29.99
check("closed: remember remote adjustment and return to zero", session, .redim(restore: 0.16))
session.brightness = 0.42
check("closed: replace the earlier adjustment", session, .redim(restore: 0.42))
session.brightness = 0
check("closed: the next dark reading never replaces the saved brightness", session, .none)
session.brightness = 0.71
session.inputIdle = 30
session.closedPanel = .adjustedWithInput
check("closed: passive relight preserves the requested value", session, .redim(restore: nil))
session.closedPanel = .dark
check(
    "closed: after a confirmed zero, allow an adjustment from a client with no session input", session,
    .redim(restore: 0.71))
session.brightness = 0.015
check("closed: a small positive level returns to zero but is unsafe to restore", session, .redim(restore: nil))
session.brightness = 0
session.lidClosed = nil
check("an unavailable sensor cannot release a deferred adjustment", session, .none)
session.lidClosed = false
session.lidAge = 0
check("opening after remote adjustments requests restoration", session, .restore(reason: "input or lid opened"))

// Lid opening
check(
    "lid opens after a long closed spell: restore at once",
    base {
        $0.dimmedByUs = true
        $0.brightness = 0
        $0.lidAge = 0
        $0.inputIdle = 5000
    },
    .restore(reason: "input or lid opened"))
check(
    "lid opened 1 s ago, nothing typed for an hour: stay lit",
    base {
        $0.lidAge = 1
        $0.inputIdle = 3600
    }, .none)

// Idle dimming with the lid open
check("idle 5 min with the lid open: dim", base { $0.inputIdle = 300 }, .dim(reason: "idle"))
for (floor, level, dims) in [
    (0.2, 0.5, true), (0.2, 0.22, true), (0.2, 0.21, false), (0.2, 0.2, false), (0.2, 0.1, false), (0, 0.03, true),
    (0, 0.02, false), (0.5, 0.45, false),
] as [(Float, Float, Bool)] {
    check(
        "idle at \(level) with a floor of \(floor)",
        base {
            $0.inputIdle = 300
            $0.idleFloor = floor
            $0.brightness = level
        }, dims ? .dim(reason: "idle") : .none)
    check(
        "a closed lid ignores the floor of \(floor)",
        base {
            $0.lidClosed = true
            $0.idleFloor = floor
            $0.brightness = level
        }, level > P.lit ? .dim(reason: "lid closed") : .none)
}
check("idle 4 min: nothing", base { $0.inputIdle = 240 }, .none)
check(
    "idle dimming off: nothing",
    base {
        $0.inputIdle = 3000
        $0.idleDimMinutes = 0
    }, .none)
check(
    "input after an idle dim: restore",
    base {
        $0.dimmedByUs = true
        $0.brightness = 0
        $0.inputIdle = 1
    }, .restore(reason: "input or lid opened"))
check(
    "open: viewing only or unregistered remote input leaves an idle dim in place",
    base {
        $0.dimmedByUs = true
        $0.brightness = 0
        $0.inputIdle = 600
    }, .none)
check(
    "open: direct or registered remote use preserves an adjusted value",
    base {
        $0.inputIdle = 0
        $0.brightness = 0.16
    }, .none)
check(
    "open: an idle relight cannot change the restore value",
    base {
        $0.dimmedByUs = true
        $0.inputIdle = 600
        $0.brightness = 0.3
    }, .redim(restore: nil))
check(
    "lid closes while idle-dimmed: stay dark",
    base {
        $0.dimmedByUs = true
        $0.brightness = 0
        $0.lidClosed = true
        $0.lidAge = 1
        $0.inputIdle = 900
    }, .none)

// Hold and setting changes
check(
    "hold ends while dimmed: restore",
    base {
        $0.dimmedByUs = true
        $0.brightness = 0
        $0.lidClosed = true
        $0.holding = false
    },
    .restore(reason: "hold ended"))
check(
    "dimming turned off while lid-dimmed: restore",
    base {
        $0.dimmedByUs = true
        $0.brightness = 0
        $0.lidClosed = true
        $0.dimOnLidClose = false
    },
    .restore(reason: "dimming off"))

func restore(
    _ name: String, _ samples: [Float?], saved: Float = 0.6, previous: Float? = nil, succeeds: Bool = true,
    writes expected: [Float], done: Bool
) {
    var values = samples.makeIterator()
    var writes: [Float] = []
    let result = P.finishRestore(
        read: { values.next() ?? nil }, saved: saved, beforeAdjustment: previous,
        write: {
            writes.append($0)
            return succeeds
        })
    if (result == .done) == done, writes == expected {
        print("ok   \(name)")
    } else {
        failed += 1
        print("FAIL \(name): done=\(result), writes=\(writes)")
    }
}
restore("invalid read cannot confirm restore", [0, 2], writes: [0.6], done: false)
restore("panel absent on wake", [nil], writes: [], done: false)
restore("retry a denied write", [0], succeeds: false, writes: [0.6], done: false)
restore("acknowledged but still dark", [0, 0], writes: [0.6], done: false)
restore("disconnected during restore", [0, nil], writes: [0.6], done: false)
restore("confirmed, even with brightness rounding", [0, 0.59], writes: [0.6], done: true)
restore("leave the user's brightness alone", [0.4], writes: [], done: true)
restore("open after two closed-lid adjustments", [0, 0.42], saved: 0.42, previous: 0.64, writes: [0.42], done: true)
restore("system relit to the old value first", [0.64, 0.42], saved: 0.42, previous: 0.64, writes: [0.42], done: true)
restore(
    "system relit at a rounded version of the old level", [0.6399, 0.42], saved: 0.42, previous: 0.64, writes: [0.42],
    done: true)
restore("wrong but visible read-back still needs verification", [0, 0.08], saved: 0.42, writes: [0.42], done: false)
restore(
    "a write acknowledged at the unchanged old level is still pending",
    [0.64, 0.64], saved: 0.42, previous: 0.64, writes: [0.42], done: false)
restore("already at the requested value", [0.42], saved: 0.42, previous: 0.64, writes: [], done: true)
restore("manual change during opening takes priority", [0.73], saved: 0.42, previous: 0.64, writes: [], done: true)
restore("rounding should not cause redundant writes", [0.64], saved: 0.64, previous: 0.64, writes: [], done: true)
restore(
    "discard invalid deferred brightness on a visible panel", [0.64], saved: .nan, previous: 0.64, writes: [],
    done: true)
restore("reopening before the built-in display is ready", [nil], saved: 0.42, previous: 0.64, writes: [], done: false)
restore("retry pending level after failed wake", [0, 0], saved: 0.42, previous: 0.64, writes: [0.42], done: false)
restore("ignore a corrupt saved value", [0], saved: .infinity, writes: [], done: false)
restore("do not restore a black screen", [0], saved: 0, writes: [], done: false)
print(failed == 0 ? "all passed" : "\(failed) failed")
exit(failed == 0 ? 0 : 1)
