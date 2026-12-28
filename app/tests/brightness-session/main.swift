import Foundation

final class Panel: BrightnessPanel {
    var value: Float = 0.64
    var readable = true
    var acceptsWrites = true
    var reportsSuccess = true
    var echo: Float?
    var writes = [Float]()
    var reads = 0
    var missAfterWrite = 0
    private var missing = 0
    var logs = [String]()

    func read() -> Float? {
        reads += 1
        if missing > 0 {
            missing -= 1
            return nil
        }
        return readable ? value : nil
    }
    func write(_ new: Float) -> Bool {
        writes.append(new)
        guard acceptsWrites else { return false }
        missing = missAfterWrite
        value = echo ?? new
        return reportsSuccess
    }
}

let domain = FileManager.default.temporaryDirectory.appending(path: "LidwardBrightnessTests.\(UUID().uuidString)").path
let store = UserDefaults(suiteName: domain)!
final class Rig {
    let panel = Panel()
    let epoch = ContinuousClock.now
    var status = DaemonStatus(
        fresh: true, installed: true, phase: "holding",
        sleepDisabled: true, displayHeld: true, displayRequested: true)
    var idleMinutes = 5
    var idleFloor: Float = 0
    var idleReads = 0
    lazy var session = start()
    func start() -> BrightnessSession {
        BrightnessSession(panel: panel, defaults: store) { [panel] in panel.logs.append($0) }
    }
    func tick(_ seconds: Int, _ lid: Bool? = true, idle: Double = 90) {
        status.lidClosed = lid
        session.tick(
            status: status, idleMinutes: idleMinutes, idleFloor: idleFloor,
            now: epoch.advanced(by: .seconds(seconds))
        ) {
            self.idleReads += 1
            return idle
        }
    }
    func dimToFloor() {
        idleFloor = 0.2
        tick(0, false)
        tick(301, false, idle: 310)
    }
    func sleepingDisplay() {
        status.choice.display = false
        (status.displayHeld, status.displayRequested) = (false, false)
    }
    func close() {
        tick(0, false)
        tick(1)
        tick(4)
        tick(5)
    }
    func adjust(_ value: Float = 0.42, at t: Int = 14, idle: Double = 0) {
        panel.value = value
        tick(t, idle: idle)
    }
}

var failed = 0
func test(_ name: String, _ run: (Rig) -> Bool) {
    defer { store.removePersistentDomain(forName: domain) }
    let ok = run(Rig())
    if !ok { failed += 1 }
    print("\(ok ? "PASS" : "FAIL")  \(name)")
}

test("update hands off a closed panel without a flash and keeps the remote adjustment") { r in
    r.close()
    r.adjust()
    guard r.session.canHandOff(lidClosed: true), !r.session.canHandOff(lidClosed: false),
        let saved = BrightnessSession.pending(in: store)
    else { return false }
    r.session = r.start()
    r.session.inherit(saved, status: r.status)
    r.tick(16)
    guard r.panel.writes == [0, 0], r.session.canHandOff(lidClosed: true) else { return false }
    r.tick(17, false)
    return r.panel.writes == [0, 0, 0.42] && !r.session.ownsPanel
}
test("a stable idle dim can update and still restores on input") { r in
    r.tick(0, false)
    r.tick(301, false, idle: 310)
    guard r.session.canHandOff(lidClosed: false), let saved = BrightnessSession.pending(in: store) else { return false }
    r.session = r.start()
    r.session.inherit(saved, status: r.status)
    r.tick(302, false, idle: 311)
    guard r.panel.writes == [0] else { return false }
    r.tick(303, false, idle: 0)
    return r.panel.writes == [0, 0.64]
}
test("defer when a write is unconfirmed or the restore record is missing") { r in
    r.panel.echo = 0.15
    r.tick(0)
    guard !r.session.canHandOff(lidClosed: true) else { return false }
    r.panel.echo = nil
    r.tick(3)
    guard r.session.canHandOff(lidClosed: true) else { return false }
    store.removeObject(forKey: "pendingBrightness")
    return !r.session.canHandOff(lidClosed: true)
}
test("service replacement tolerates a short gap but never leaves the display dark indefinitely") { r in
    r.close()
    r.status.fresh = false
    for t in [6, 8, 15, 16] {
        r.session.tick(status: r.status, idleMinutes: 5, replacingService: true, now: r.epoch.advanced(by: .seconds(t)))
        { 0 }
        if t < 16 && r.panel.value != 0 { return false }
    }
    return r.panel.writes == [0, 0.64] && !r.session.ownsPanel
}
test("two remote adjustments stay dark and reopen with the latest") { r in
    r.close()
    r.adjust(0.16)
    r.adjust(0.42, at: 25)
    r.tick(36, false)
    return r.panel.writes == [0, 0, 0, 0.42] && !r.session.ownsPanel
}
test("a missing lid reading keeps the dim of a display that may sleep") { r in
    r.close()
    r.adjust()
    r.sleepingDisplay()
    r.tick(15, nil)
    guard r.panel.value == 0 else { return false }
    r.tick(16, false)
    return r.panel.value == 0.42 && !r.session.ownsPanel
}
test("unknown lid preserves an idle dim until the idle timer is disabled") { r in
    r.tick(0, false)
    r.tick(301, false, idle: 310)
    r.tick(302, nil)
    guard r.panel.value == 0 else { return false }
    r.idleMinutes = 0
    r.tick(303, nil)
    return r.panel.value == 0.64 && !r.session.ownsPanel
}
test("only input after the idle dim can restore through a missing lid reading") { r in
    r.tick(0, false)
    r.tick(300, false, idle: 300)
    for t in 301...900 { r.tick(t, nil, idle: Double(t)) }
    guard r.panel.writes == [0] else { return false }
    r.tick(901, nil, idle: 0.4)
    r.tick(902, nil, idle: 0)
    return r.panel.writes == [0, 0.64] && !r.session.ownsPanel
}
test("a confirmed close with no panel reading survives a sensor gap and restart") { r in
    r.tick(0, false)
    r.tick(301, false, idle: 360)
    r.panel.readable = false
    r.tick(302)
    r.panel.readable = true
    r.tick(303, nil, idle: 0)
    r.session = r.start()
    r.tick(304, nil, idle: 0)
    guard r.panel.writes == [0], r.session.ownsPanel else { return false }
    r.tick(305, false)
    return r.panel.writes == [0, 0.64]
}
test("restarting with an idle dim and missing lid waits for fresh input") { r in
    r.tick(0, false)
    r.tick(300, false, idle: 300)
    r.session = r.start()
    r.tick(301, nil, idle: 90)
    guard r.panel.writes == [0] else { return false }
    r.tick(302, nil, idle: 0.1)
    return r.panel.writes == [0, 0.64] && !r.session.ownsPanel
}
test("input, partial restore and restart during one continuous lid outage") { r in
    r.tick(0, false)
    r.tick(301, false, idle: 301)
    r.panel.echo = 0.08
    r.tick(302, nil, idle: 0.1)
    r.session = r.start()
    r.panel.echo = nil
    r.tick(303, nil, idle: 1.1)
    return r.panel.writes == [0, 0.64, 0.64] && !r.start().ownsPanel
}
test("a pre-close event cannot give a passive change priority over later adjustments") { r in
    r.close()
    r.adjust(0.50, at: 10, idle: 11)
    r.tick(11)
    r.adjust(0.42, at: 65, idle: 66)
    r.tick(66, false)
    return r.panel.value == 0.42 && !r.session.ownsPanel
}
for delay in [9, 10] {
    test("stable darkness preserves a remote change without input at +\(delay)s") { r in
        r.close()
        r.adjust(at: 1 + delay, idle: 500)
        r.tick(15, false)
        return r.panel.writes == [0, 0, 0.42]
    }
}
test("a relight right after the first zero is not evidence of a remote change") { r in
    r.tick(0, false)
    r.tick(1)
    r.adjust(at: 2, idle: 500)
    r.tick(3, false)
    return r.panel.writes == [0, 0, 0.64]
}
test("old level arrives a tick before the lid signal") { r in
    r.close()
    r.adjust()
    r.adjust(0.64, at: 17, idle: 3)
    guard r.panel.value == 0 else { return false }
    r.tick(18, false)
    return r.panel.value == 0.42
}
test("return to original brightness while the lid really stays closed") { r in
    r.close()
    r.adjust()
    r.adjust(0.64, at: 17)
    r.tick(18)
    r.tick(19)
    r.tick(20, false)
    return r.panel.value == 0.64
}
test("a different choice on opening wins") { r in
    r.close()
    r.adjust()
    r.panel.value = 0.82
    r.tick(18, false)
    return r.panel.value == 0.82 && !r.session.ownsPanel
}
test("rejected re-dim reports retry and clears it when dark") { r in
    r.close()
    r.panel.acceptsWrites = false
    r.adjust()
    guard r.panel.value == 0.42, r.session.state == .retrying, r.session.ownsPanel else { return false }
    r.panel.acceptsWrites = true
    r.tick(15)
    guard r.session.state == .dark, r.panel.value == 0 else { return false }
    r.tick(16, false)
    return r.panel.value == 0.42 && r.session.state == .normal
}
for initial in [true, false] {
    test("partial change with a reported write failure and restart, initial: \(initial)") { r in
        if !initial { r.close() }
        r.panel.reportsSuccess = false
        r.panel.echo = 0.08
        r.tick(10, initial)
        guard BrightnessSession.pending(in: store)?.unconfirmed?.observed == 0.08 else { return false }
        r.panel.reportsSuccess = true
        r.panel.echo = nil
        r.session = r.start()
        r.tick(11, false)
        return r.panel.value == 0.64 && !r.session.ownsPanel
    }
}
test("a visible but wrong read-back is retried") { r in
    r.close()
    r.adjust()
    r.panel.echo = 0.08
    r.tick(17, false)
    guard r.session.ownsPanel, r.session.state == .retrying else { return false }
    r.panel.echo = nil
    r.tick(18, false)
    return r.panel.value == 0.42 && !r.session.ownsPanel
}
for userChoice in [nil, Float(0.82)] {
    test("restart after a partial restore, manual change: \(userChoice != nil)") { r in
        r.close()
        r.panel.echo = 0.08
        r.tick(10, false)
        guard BrightnessSession.pending(in: store)?.unconfirmed?.observed == 0.08 else { return false }
        r.panel.echo = nil
        r.session = r.start()
        r.panel.readable = false
        r.session.restore(reason: "startup")
        r.panel.readable = true
        if let userChoice { r.panel.value = userChoice }
        r.session = r.start()
        r.tick(11, false)
        return r.panel.value == (userChoice ?? 0.64) && r.panel.writes.count == (userChoice == nil ? 3 : 2)
            && !r.start().ownsPanel
    }
}
for count in [1, 2] {
    for restart in [false, true] {
        for choice in [nil, Float(0.28), Float(0.82)] {
            test("lost \(count) reads after partial restore, restart \(restart), new level \(choice ?? -1)") { r in
                r.close()
                r.panel.missAfterWrite = count
                r.panel.echo = 0.08
                r.tick(10, false)
                guard let interrupted = BrightnessSession.pending(in: store)?.unconfirmed,
                    interrupted.restoring, interrupted.observed == (count == 1 ? 0.08 : nil)
                else { return false }
                r.panel.missAfterWrite = 0
                r.panel.echo = nil
                if restart { r.session = r.start() }
                if let choice { r.panel.value = choice }
                r.tick(12, false, idle: choice == 0.28 && count == 2 ? 0 : 90)
                return r.panel.value == (choice ?? 0.64) && !r.start().ownsPanel
                    && r.panel.writes.count == (choice == nil ? 3 : 2)
            }
        }
        test("partial dim with \(count) lost reads, restart \(restart)") { r in
            r.panel.missAfterWrite = count
            r.panel.echo = 0.08
            r.tick(10, true)
            r.panel.missAfterWrite = 0
            r.panel.echo = nil
            if restart { r.session = r.start() }
            r.tick(11, false)
            return r.panel.value == 0.64 && !r.start().ownsPanel
        }
    }
}
test("a partial re-dim cannot become the new target after a restart") { r in
    r.close()
    r.panel.echo = 0.08
    r.adjust()
    r.panel.echo = nil
    r.session = r.start()
    r.tick(16, false)
    return r.panel.value == 0.42 && !r.session.ownsPanel
}
test("a re-dim that can’t be read doesn’t replace the choice") { r in
    r.close()
    (r.panel.echo, r.panel.missAfterWrite) = (0.08, 2)
    r.adjust()
    (r.panel.echo, r.panel.missAfterWrite) = (nil, 0)
    for second in 15...20 { r.tick(second) }
    guard r.panel.value == 0 else { return false }
    r.tick(21, false)
    return r.panel.value == 0.42 && !r.session.ownsPanel
}
test("opening after a partial re-dim restores the choice, not the failed write") { r in
    r.close()
    r.panel.echo = 0.08
    r.adjust()
    guard r.session.state == .retrying, r.panel.value == 0.08 else { return false }
    r.panel.echo = nil
    r.tick(15, false)
    return r.panel.value == 0.42 && !r.session.ownsPanel
}
test("a local choice after a partial re-dim survives opening") { r in
    r.close()
    r.panel.echo = 0.08
    r.adjust()
    r.panel.echo = nil
    r.panel.value = 0.82
    r.tick(15, false)
    return r.panel.value == 0.82 && !r.session.ownsPanel && r.panel.writes == [0, 0]
}
test("a fresh local change during a retry is left alone") { r in
    r.close()
    r.adjust()
    r.panel.echo = 0.08
    r.tick(17, false)
    r.panel.echo = nil
    r.panel.value = 0.82
    r.tick(18, false)
    return r.panel.value == 0.82 && !r.session.ownsPanel
}

test("unreported changes still work after restarting") { r in
    r.close()
    r.adjust(0.16, idle: 90)
    r.session = r.start()
    r.tick(16)
    r.tick(19)
    r.adjust(at: 50, idle: 120)
    r.tick(52, false)
    return r.panel.value == 0.42 && !r.start().ownsPanel
}
test("a change arriving just after a dark restart is not lost during settling") { r in
    r.close()
    r.adjust(0.16, idle: 90)
    r.session = r.start()
    r.tick(16)
    r.adjust(0.42, at: 17, idle: 100)
    guard r.panel.value == 0, r.session.state == .dark else { return false }
    r.tick(19, idle: 102)
    r.tick(20, false)
    return r.panel.value == 0.42
}
test("a restart resumes a dark hold of a display that may sleep") { r in
    r.close()
    r.adjust()
    r.sleepingDisplay()
    r.session = r.start()
    r.tick(16)
    guard r.panel.value == 0, r.session.ownsPanel else { return false }
    r.tick(17, false)
    return r.panel.value == 0.42 && !r.session.ownsPanel
}
test("post-close input in the first second changes the restore level") { r in
    r.tick(0, false)
    r.tick(1)
    r.panel.value = 0.39
    r.session.tick(status: r.status, idleMinutes: r.idleMinutes, now: r.epoch.advanced(by: .milliseconds(1250))) {
        0.05
    }
    r.tick(2, false)
    return r.panel.writes == [0, 0, 0.39] && !r.session.ownsPanel
}
test("a user change less than one second after the last open sample survives closing") { r in
    r.tick(0, false)
    r.panel.value = 0.31
    r.status.lidClosed = true
    r.session.tick(status: r.status, idleMinutes: r.idleMinutes, now: r.epoch.advanced(by: .milliseconds(450))) { 0.12 }
    r.tick(1, false)
    return r.panel.writes == [0, 0.31] && !r.session.ownsPanel
}
test("a brief close dims on the first report and restores on the first open report") { r in
    r.idleMinutes = 0
    r.tick(0, false)
    r.tick(1)
    guard r.panel.writes == [0], r.session.state == .dark else { return false }
    r.tick(2, false)
    return r.panel.writes == [0, 0.64] && !r.session.ownsPanel
}
test("restart with a relit panel reasserts darkness and retains the saved level") { r in
    r.close()
    r.session = r.start()
    r.panel.value = 0.82
    r.tick(16)
    guard r.panel.value == 0 else { return false }
    r.tick(17, false)
    return r.panel.writes == [0, 0, 0.64] && !r.session.ownsPanel
}
test("a change with input stays protected from passive relighting after restart") { r in
    r.close()
    r.adjust()
    r.session = r.start()
    r.tick(16)
    r.tick(19)
    r.adjust(0.73, at: 50, idle: 36)
    r.tick(52, false)
    return r.panel.value == 0.42
}
test("handoff keeps a remote choice when macOS restores the pre-close level") { r in
    r.close()
    r.adjust()
    guard let prior = BrightnessSession.pending(in: store) else { return false }
    r.session = r.start()
    r.session.inherit(prior, status: r.status)
    r.tick(17)
    guard r.panel.value == 0, BrightnessSession.pending(in: store) == prior else { return false }
    r.panel.value = 0.64
    r.tick(18, false)
    return r.panel.value == 0.42 && !r.session.ownsPanel
}
test("back off repeated denied writes, log once, then recover") { r in
    r.panel.acceptsWrites = false
    r.tick(1)
    for t in 2...32 { r.tick(t) }
    guard r.panel.writes.count == 8, r.panel.logs.count == 1,
        r.session.state == .retrying, !r.session.ownsPanel
    else { return false }
    r.panel.acceptsWrites = true
    r.tick(33)
    return r.panel.value == 0 && r.session.state == .dark && r.panel.logs.count == 3
        && r.panel.logs[1].contains("8 failed attempts")
}
test("opening does not wait for dim retry") { r in
    r.close()
    r.panel.acceptsWrites = false
    r.adjust()
    r.tick(15)
    r.panel.value = 0
    r.panel.acceptsWrites = true
    r.tick(16, false)
    return r.panel.value == 0.42 && !r.session.ownsPanel
}
test("recovery after read failure does not lose the level or spam the log") { r in
    r.close()
    r.panel.readable = false
    for t in 14...45 { r.tick(t, false) }
    guard r.panel.logs.count == 2, r.session.ownsPanel else { return false }
    r.panel.readable = true
    for t in 46...51 { r.tick(t, false) }
    return r.panel.value == 0.64 && !r.session.ownsPanel && r.panel.writes == [0, 0.64]
}
test("quit bypasses restore backoff") { r in
    r.close()
    r.panel.readable = false
    r.tick(15, false)
    r.tick(16, false)
    r.panel.readable = true
    r.session.restore(reason: "quit", now: r.epoch.advanced(by: .seconds(16)))
    return r.panel.value == 0.64 && !r.session.ownsPanel
}
test("recent lit sample survives a drop at closing") { r in
    r.tick(0, false)
    r.panel.value = 0.12
    r.tick(4)
    r.tick(9, false)
    return r.panel.writes == [0, 0.64]
}
test("new input after the sample makes the actual reading win") { r in
    r.tick(0, false)
    r.panel.value = 0.12
    r.tick(4, idle: 1)
    r.tick(9, false)
    return r.panel.writes == [0, 0.12]
}
test("pre-close sample never lights a panel already dark") { r in
    r.tick(0, false)
    r.panel.value = 0
    r.tick(1)
    r.tick(4)
    r.tick(9, false)
    return r.panel.writes.isEmpty && !r.session.ownsPanel
}
test("first dark reading invalidates the old sample for a later adjustment") { r in
    r.tick(0, false)
    r.panel.value = 0
    r.tick(1)
    r.tick(4)
    r.adjust(0.16, at: 7, idle: 120)
    r.tick(9, false)
    return r.panel.writes == [0, 0.16]
}
test("an idle screen left to macOS is never dimmed") { r in
    r.sleepingDisplay()
    r.tick(0, false)
    r.tick(301, false, idle: 310)
    return r.idleReads == 0 && r.panel.writes.isEmpty
}
test("a display that may sleep still goes dark with the lid and comes back") { r in
    r.sleepingDisplay()
    r.tick(0, false)
    r.tick(302)
    r.tick(305)
    guard r.panel.writes == [0] else { return false }
    r.tick(306, false)
    return r.panel.writes == [0, 0.64] && !r.session.ownsPanel
}
test("leaving the screen to macOS ends an idle dim") { r in
    r.tick(0, false)
    r.tick(301, false, idle: 310)
    guard r.session.ownsPanel else { return false }
    r.sleepingDisplay()
    r.tick(302, false, idle: 311)
    return r.panel.value == 0.64 && !r.session.ownsPanel
}
test("opening bypasses a pending restore retry from the closed state") { r in
    r.close()
    (r.status.phase, r.status.sleepDisabled) = ("released", false)
    (r.status.displayHeld, r.status.displayRequested) = (false, false)
    r.panel.readable = false
    r.tick(10)
    r.tick(11)
    r.panel.readable = true
    r.tick(12, false)
    return r.panel.value == 0.64 && !r.session.ownsPanel
}
test("restored input source protects the next choice when the original was unreported") { r in
    r.close()
    r.adjust(0.16, at: 15, idle: 110)
    r.session = r.start()
    r.tick(16)
    r.tick(19)
    r.adjust(0.42, at: 26)
    r.adjust(0.75, at: 57, idle: 31)
    r.tick(59, false)
    return r.panel.value == 0.42
}
test("expired sample is not used") { r in
    r.tick(0, false)
    r.panel.value = 0.34
    r.tick(23)
    r.tick(24, false)
    return r.panel.writes == [0, 0.34]
}
test("dark minute makes no more writes or input calls") { r in
    r.close()
    let reads = r.idleReads
    for t in 6...65 { r.tick(t) }
    return r.panel.writes == [0] && r.idleReads == reads
}
test("idle dimming is released by keyboard or remote input") { r in
    r.tick(0, false)
    r.tick(301, false, idle: 360)
    r.tick(302, false, idle: 0)
    return r.panel.writes == [0, 0.64]
}
test("an idle dim stops at the chosen level, stays there and returns on input") { r in
    r.dimToFloor()
    for t in 302...360 { r.tick(t, false, idle: Double(t)) }
    guard r.panel.writes == [0.2], r.session.state == .dark else { return false }
    r.tick(361, false, idle: 0)
    return r.panel.writes == [0.2, 0.64] && !r.session.ownsPanel
}
test("an idle dim never brightens a darker panel") { r in
    r.panel.value = 0.15
    r.dimToFloor()
    r.tick(302, false, idle: 311)
    return r.panel.writes.isEmpty && !r.session.ownsPanel
}
test("a changed level applies to the next dim, not upwards to this one") { r in
    r.dimToFloor()
    r.idleFloor = 0.4
    r.tick(302, false, idle: 311)
    guard r.panel.writes == [0.2] else { return false }
    r.idleFloor = 0.1
    r.tick(303, false, idle: 312)
    guard r.panel.writes == [0.2, 0.1] else { return false }
    r.tick(304, false, idle: 0)
    return r.panel.writes == [0.2, 0.1, 0.64] && !r.session.ownsPanel
}
test("closing the lid on an idle dim goes dark and opens at the first level") { r in
    r.dimToFloor()
    r.tick(310)
    r.tick(313)
    guard r.panel.writes == [0.2, 0] else { return false }
    r.tick(320, false)
    return r.panel.writes == [0.2, 0, 0.64] && !r.session.ownsPanel
        && r.panel.logs.prefix(2) == ["dimmed to 0.2 (idle; restore 0.64)", "dimmed to 0.0 (lid closed; restore 0.64)"]
}
test("macOS showing the idle level again after closing is not a new choice") { r in
    r.dimToFloor()
    r.tick(310)
    r.panel.value = 0.2
    r.tick(325, idle: 0)
    r.tick(330, false)
    return r.panel.value == 0.64 && !r.session.ownsPanel
}
test("closing and opening within a second still returns the first level") { r in
    r.dimToFloor()
    r.tick(310)
    r.panel.value = 0.2
    r.tick(311, false, idle: 0)
    return r.panel.value == 0.64 && !r.session.ownsPanel
}
test("the idle level picked by hand right after a dim is a choice") { r in
    r.dimToFloor()
    r.tick(302, false, idle: 0)
    guard r.panel.value == 0.64 else { return false }
    r.panel.value = 0.2
    r.tick(303, false, idle: 0)
    return r.panel.value == 0.2 && !r.session.ownsPanel
}
for (name, again, restart) in [("", false, false), (", held again", true, false), (", after a restart", false, true)] {
    for (level, expected) in [(Float(0.2), Float(0.64)), (0.35, 0.35)] {
        test("hold ended on a closed idle dim\(name): macOS opens at \(level)") { r in
            r.dimToFloor()
            r.tick(310)
            r.status.phase = "released"
            r.tick(311)
            guard r.panel.value == 0.64, !r.session.ownsPanel else { return false }
            if restart { r.session = r.start() }
            if again { r.status.phase = "holding" }
            r.tick(330)
            r.panel.value = level
            for t in 340...342 { r.tick(t, false, idle: 0) }
            guard r.panel.value == expected else { return false }
            r.panel.value = 0.2
            r.tick(343, false, idle: 0)
            return r.panel.value == 0.2 && !r.session.ownsPanel
        }
    }
}
for restart in [false, true] {
    test("hold ended on a closed idle dim to 0%: it doesn't open black\(restart ? ", after a restart" : "")") { r in
        r.tick(0, false)
        r.tick(301, false, idle: 310)
        for t in 310...315 { r.tick(t) }
        r.status.phase = "released"
        r.tick(316)
        guard r.panel.writes == [0, 0.64], !r.session.ownsPanel else { return false }
        if restart { r.session = r.start() }
        r.panel.value = 0
        r.tick(330, false, idle: 0)
        return r.panel.value == 0.64 && !r.session.ownsPanel
    }
}
for quit in [true, false] {
    test("0% picked after an idle dim to 0% ended with the \(quit ? "app" : "service") is a choice") { r in
        r.tick(0, false)
        r.tick(301, false, idle: 310)
        if quit {
            r.session.restore(reason: "quit")
        } else {
            r.status.fresh = false
            for t in 302...306 { r.tick(t, false, idle: Double(t)) }
        }
        guard r.panel.writes == [0, 0.64], !r.session.ownsPanel else { return false }
        r.panel.value = 0
        if quit { r.session = r.start() }
        r.status.fresh = true
        for t in 400...402 { r.tick(t, false, idle: 0) }
        return r.panel.writes == [0, 0.64] && !r.session.ownsPanel
    }
}
test("an idle dim after an opening that couldn't be restored still ends with input") { r in
    r.idleFloor = 0.2
    r.close()
    r.panel.readable = false
    for t in 10...311 { r.tick(t, false, idle: Double(t)) }
    r.panel.readable = true
    r.panel.value = 0.64
    r.tick(320, false, idle: 320)
    guard r.panel.writes == [0, 0.2] else { return false }
    r.tick(321, false, idle: 0)
    return r.panel.value == 0.64 && !r.session.ownsPanel
}
test("an idle dim at the chosen level survives an update and a restart") { r in
    r.dimToFloor()
    guard r.session.canHandOff(lidClosed: false), let saved = BrightnessSession.pending(in: store) else { return false }
    r.session = r.start()
    r.session.inherit(saved, status: r.status)
    r.tick(302, false, idle: 311)
    guard r.panel.writes == [0.2], r.session.ownsPanel else { return false }
    r.tick(303, false, idle: 0)
    return r.panel.writes == [0.2, 0.64] && !r.session.ownsPanel
}
test("a panel that rounds the chosen level is not written again") { r in
    r.panel.echo = 0.206
    r.dimToFloor()
    for t in 302...330 { r.tick(t, false, idle: Double(t)) }
    return r.panel.writes == [0.2] && r.session.state == .dark
}
test("an idle dim confirmed a moment later is still ours after closing and opening") { r in
    r.panel.echo = 0.64
    r.dimToFloor()
    r.panel.echo = nil
    r.panel.value = 0.2
    r.tick(303, false, idle: 312)
    r.tick(310)
    r.panel.value = 0.2
    r.tick(311, false, idle: 0)
    return r.panel.value == 0.64 && !r.session.ownsPanel
}
test("a level chosen while the app was gone wins over an old idle dim") { r in
    r.dimToFloor()
    r.session = r.start()
    r.panel.value = 0.4
    r.session.restore(reason: "previous run")
    return r.panel.writes == [0.2] && r.panel.value == 0.4 && !r.session.ownsPanel
}
test("an old idle dim that is still showing is undone") { r in
    r.dimToFloor()
    r.session = r.start()
    r.session.restore(reason: "previous run")
    return r.panel.writes == [0.2, 0.64] && !r.session.ownsPanel
}
test("turning up a dimmed screen past its first level wins") { r in
    r.dimToFloor()
    r.panel.value = 0.8
    r.tick(302, false, idle: 0)
    return r.panel.writes == [0.2] && r.panel.value == 0.8 && !r.session.ownsPanel
}
test("without a service the idle level is a choice like any other") { r in
    r.dimToFloor()
    r.status.fresh = false
    for t in 302...306 { r.tick(t) }
    guard r.panel.value == 0.64 else { return false }
    r.panel.value = 0.2
    for t in 400...404 { r.tick(t) }
    return r.panel.value == 0.2 && !r.session.ownsPanel
}
test("duplicate notifications cannot turn a single missing report into a restore") { r in
    r.close()
    r.status.fresh = false
    r.tick(7)
    r.session.tick(status: r.status, idleMinutes: 5, now: r.epoch.advanced(by: .milliseconds(7999))) { 0 }
    r.status.fresh = true
    r.tick(8)
    r.status.fresh = false
    r.tick(9)
    guard r.panel.writes == [0] else { return false }
    r.tick(10)
    return r.panel.writes == [0, 0.64] && !r.session.ownsPanel
}
test("a steady dark tick reads the panel once") { r in
    r.close()
    let reads = r.panel.reads
    r.tick(7)
    guard r.panel.reads == reads + 1 else { return false }
    r.panel.value = 0.4
    r.tick(8, idle: 0)
    return r.panel.value == 0
}
test("no new dim without a confirmed hold") { r in
    r.status.sleepDisabled = false
    r.close()
    return r.panel.writes.isEmpty && !r.session.ownsPanel
}
test("a flag retry does not hand back the display early") { r in
    r.close()
    r.status.sleepDisabled = false
    r.tick(10)
    guard r.panel.value == 0 else { return false }
    r.status.displayHeld = false
    r.tick(11)
    return r.panel.value == 0.64 && !r.session.ownsPanel
}
exit(failed == 0 ? 0 : 1)
