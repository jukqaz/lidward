import AppKit

/// Checks the triggers the service can’t see and answers for all of them at
/// once. Names of apps and times never leave this app.
final class TriggerWatcher {
    /// A display is gone for a moment after sleep.
    private static let gap = Duration.seconds(5)

    private let preferences: Preferences
    private var lease = Lease()
    /// A brief gap in the power reading is not a change.
    private var plugged = false
    private var inFront: String?
    var front = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    /// Triggers that were met when the user turned it off. Each counts again
    /// once it was not met.
    var muted: Set<String> {
        didSet { if muted != oldValue { preferences.muted = muted } }
    }
    private var unmet: [String: ContinuousClock.Instant] = [:]

    init(_ preferences: Preferences) {
        self.preferences = preferences
        muted = preferences.muted
    }

    /// The triggers that are met, except the muted ones.
    func met(_ triggers: [Trigger], _ status: DaemonStatus, muted: Set<String>? = nil) -> [Trigger] {
        let muted = muted ?? self.muted
        return allMet(triggers, status).filter { !muted.contains($0.id) }
    }

    /// The arguments for the service, or nil while it knows enough.
    func tick(_ triggers: [Trigger], _ status: DaemonStatus, now: ContinuousClock.Instant = .now) -> [String]? {
        guard status.running else {
            lease.end()
            return nil
        }
        let all = Set(allMet(triggers, status).map(\.id))
        // Turned off here, in the terminal, or by another user of this Mac.
        if status.offAt != preferences.offAt {
            preferences.offAt = status.offAt
            if status.offAt != nil { muted = all }
        }
        unmet = unmet.filter { muted.contains($0.key) && !all.contains($0.key) }
        for id in muted.subtracting(all) {
            let since = unmet[id] ?? now
            unmet[id] = since
            if since.duration(to: now) >= Self.gap { muted.remove(id) }
        }
        guard status.choice.others else {
            lease.end()
            return nil
        }
        return lease.next(met: !all.isSubset(of: muted), known: status.met, now: now)
    }

    func failed() { lease.failed() }

    /// While someone else uses this Mac, their triggers count.
    func pause() { lease.end() }

    func allMet(_ triggers: [Trigger], _ status: DaemonStatus) -> [Trigger] {
        let active = triggers.filter(\.active)
        guard !active.isEmpty else { return [] }
        if ["AC", "battery"].contains(status.power) { plugged = status.power == "AC" }
        let now = surroundings(Set(active.flatMap(\.conditions)), status)
        return active.filter(now.meet)
    }

    /// Reads only what a chosen condition needs.
    private func surroundings(_ needed: Set<Trigger.Condition>, _ status: DaemonStatus) -> Surroundings {
        var s = Surroundings(plugged: plugged)
        if needed.contains(.display) {
            // A mirrored display has no screen of its own, but the lid stops mattering.
            s.externalDisplay = status.clamshellSleeps == false || NSScreen.screens.contains { !$0.isBuiltIn }
        }
        if needed.contains(.apps) {
            s.running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            // Lidward itself, as while it asks something, replaces no app.
            let front = front()
            if front != Bundle.main.bundleIdentifier { inFront = front }
            s.inFront = inFront.flatMap { s.running.contains($0) ? $0 : nil }
        }
        if needed.contains(.hours) {
            let now = Calendar.current.dateComponents([.weekday, .hour, .minute], from: Date())
            (s.weekday, s.minute) = (now.weekday ?? 1, (now.hour ?? 0) * 60 + (now.minute ?? 0))
        }
        return s
    }
}

extension NSScreen {
    fileprivate var isBuiltIn: Bool {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number.map { CGDisplayIsBuiltin($0.uint32Value) != 0 } ?? true
    }
}
