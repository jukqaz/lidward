import Foundation

protocol BrightnessPanel {
    func read() -> Float?
    @discardableResult func write(_ value: Float) -> Bool
}

/// The display belongs to the active login session. Only the restore record
/// survives a restart, including a partial write's read-back. Retry
/// deadlines and lid transitions belong to the current session.
final class BrightnessSession {
    typealias Instant = ContinuousClock.Instant
    private typealias Policy = BrightnessPolicy

    enum State {
        case normal, dark, checking, retrying
    }

    struct Saved: Codable, Equatable {
        var level: Float
        let original: Float
        var forLid: Bool
        var withInput = false
        /// The level of an idle dim. Kept while the lid is closed on it: macOS
        /// can show it again on opening, and it is still not a choice.
        var idleLevel: Float?
        struct Unconfirmed: Codable, Equatable {
            let restoring: Bool
            let observed: Float?
            var from: Float?
            var writtenAt: TimeInterval?

            func interruptedRange(target: Float, idle: () -> TimeInterval) -> ClosedRange<Float>? {
                guard observed == nil, let from, (0...1).contains(from), let writtenAt else { return nil }
                let age = ProcessInfo.processInfo.systemUptime - writtenAt
                // A newer input or a different boot can mean a fresh choice.
                guard age >= 0, age < idle() else { return nil }
                let to: Float = restoring ? target : 0
                return min(from, to)...max(from, to)
            }
        }
        var unconfirmed: Unconfirmed?

        func showsIdleLevel(_ current: Float) -> Bool {
            idleLevel.map { BrightnessPolicy.matches(current, $0) } == true
        }
    }

    private let panel: BrightnessPanel
    private let defaults: UserDefaults
    private let log: (String) -> Void
    private static let key = "pendingBrightness"
    private static let givenBackKey = "givenBackBrightness"
    private var saved: Saved? { didSet { if saved != oldValue { store(saved, Self.key) } } }
    /// The last idle dim after its end. macOS can still show its level when
    /// the lid opens.
    private var givenBack: Saved? { didSet { if givenBack != oldValue { store(givenBack, Self.givenBackKey) } } }
    var ownsPanel: Bool { saved != nil }
    /// The record comes from a previous run. The user may have chosen another
    /// level since.
    private var leftover = false
    private(set) var state: State = .normal
    private var lastLid: Bool?
    /// A previously owned and still-dark panel has no new closing edge.
    private var lidChangedAt: Instant?
    private var idleDimmedAt: Instant?
    private var missingSince: Instant?
    private var stableZero = false
    private var openSample: (at: Instant, value: Float?)?
    private var possibleOpen: (at: Instant, withInput: Bool)?
    private var failure: (restoring: Bool, count: Int, retryAt: Instant)?

    private func store(_ record: Saved?, _ key: String) {
        if let record {
            defaults.set(try? PropertyListEncoder().encode(record), forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    static func pending(in defaults: UserDefaults = .standard, _ key: String = key) -> Saved? {
        guard let data = defaults.data(forKey: key),
            let record = try? PropertyListDecoder().decode(Saved.self, from: data),
            record.level > Policy.lit, record.level <= 1
        else { return nil }
        return record
    }

    // Pass a confirmed dim through an update without briefly relighting the panel.
    func canHandOff(lidClosed: Bool?) -> Bool {
        guard let saved else { return true }
        return state == .dark && saved.forLid == lidClosed && possibleOpen == nil && Self.pending(in: defaults) == saved
    }

    func inherit(_ prior: Saved, status: DaemonStatus) {
        // An idle dim already passed its delay. The next tick checks for input.
        if saved == prior, !prior.forLid, prior.unconfirmed == nil, status.lidClosed == false {
            lastLid = false
            leftover = false
            return
        }
        // Older apps restore on quit. Recover the source only if that same level is still lit.
        guard saved == nil, prior.forLid, status.holding, status.lidClosed == true,
            status.displaySettled, let current = panel.read(),
            current > Policy.lit, Policy.matches(current, prior.level)
        else { return }
        saved = prior
    }

    init(
        panel: BrightnessPanel, defaults: UserDefaults = .standard,
        log: @escaping (String) -> Void
    ) {
        self.panel = panel
        self.defaults = defaults
        self.log = log
        saved = Self.pending(in: defaults)
        givenBack = Self.pending(in: defaults, Self.givenBackKey)
        leftover = ownsPanel
        if ownsPanel { state = .checking }
    }

    /// Only a reading that still describes the panel at the end of this
    /// tick can be reused by the menu. Never carry it across ticks.
    @discardableResult func tick(
        status: DaemonStatus, idleMinutes: Int, idleFloor: Float = 0, replacingService: Bool = false,
        now: Instant = .now, sessionIdle: () -> TimeInterval
    ) -> Float? {
        // A single missing report can trigger several folder notifications
        // and menu refreshes before the next one-second sample.
        if !status.running && status.installed && ownsPanel {
            let since = missingSince ?? now
            missingSince = since
            let grace = replacingService && state == .dark ? 10 : 1
            guard now >= since.advanced(by: .seconds(grace)) else { return nil }
        } else {
            missingSince = nil
        }
        let lid = status.running ? status.lidClosed : false
        let continuing = status.running && (status.wantsHold || status.phase == "unknown-power")
        let holding = status.holding || (continuing && ownsPanel)
        // The display assertion may outlive the setting while macOS retries a release.
        let settled = status.displaySettled
        let idleDelay = status.choice.display ? idleMinutes : 0
        if lid == nil && !ownsPanel { lastLid = nil }
        if let lid, lastLid != lid {
            let rejoining = lastLid == nil && lid && saved?.forLid == true
            lastLid = lid
            possibleOpen = nil
            if rejoining && holding && settled && panel.read() == 0 {
                lidChangedAt = nil
                stableZero = true
                recovered(.dark)
                return 0
            }
            lidChangedAt = now
            stableZero = false
            if !lid {
                openSample = nil
                failure?.retryAt = now
            }
        }
        // A confirmed close takes precedence even if the next panel read
        // fails. A subsequent gap must not turn remote input into a relight.
        if lid == true, saved?.forLid == false {
            saved?.forLid = true
            idleDimmedAt = nil
        }
        // The level of an ended idle dim is no choice: take it back and restore.
        if lid == false, !ownsPanel, let ended = givenBack, let current = panel.read() {
            if ended.showsIdleLevel(current) { saved = ended } else if status.running { givenBack = nil }
        }
        var input = Policy.Inputs(
            holding: holding, displayHeld: settled, lidClosed: lid, idleDimMinutes: idleDelay, idleFloor: idleFloor,
            idleLevel: saved?.idleLevel,
            lidAge: lidChangedAt.map { $0.duration(to: now) / .seconds(1) } ?? .infinity,
            inputIdle: .infinity, dimmedByUs: ownsPanel, dimmedForLid: saved?.forLid ?? true,
            closedPanel: saved?.withInput == true ? .adjustedWithInput : (stableZero ? .dark : .settling),
            brightness: nil)
        if holding && settled && idleDelay > 0 {
            if lid == false {
                input.inputIdle = sessionIdle()
            } else if lid == nil, lastLid != true, saved?.forLid == false {
                // On restart the saved reason is our only evidence of an
                // open lid. Require fresh input in this session.
                let start = idleDimmedAt ?? now
                idleDimmedAt = start
                input.idleDimAge = start.duration(to: now) / .seconds(1)
                input.retryIdleRestore = saved?.unconfirmed?.restoring == true
                input.inputIdle = sessionIdle()
            }
        }
        if !holding || lid == nil { openSample = nil }
        if !Policy.wants(input) {
            possibleOpen = nil
            if case .restore(let reason) = Policy.decide(input) {
                restore(reason: reason, now: now, force: false, sessionIdle: sessionIdle)
                // The service saw it open: what comes now is a choice.
                if status.running, lid == false { givenBack = nil }
            } else if !ownsPanel {
                failure = nil
                state = .normal
                // Sample sparingly. A closing lid can obscure the ambient light
                // sensor before the first closed report reaches us.
                if holding && lid == false,
                    openSample.map({ now >= $0.at.advanced(by: .seconds(10)) }) ?? true
                {
                    openSample = (now, panel.read())
                    return openSample?.value
                }
            } else if lid == nil {
                state = .checking
            }
            return nil
        }

        if failure?.restoring == true { failure = nil }
        let observed = saved?.unconfirmed?.observed
        if observed == nil && !ready(now) { return nil }
        guard let current = panel.read(), (0...1).contains(current) else {
            openSample = nil
            if ready(now) { failed(now, restoring: false) }
            return nil
        }
        input.brightness = current
        if lid == true, ownsPanel, current > Policy.lit { input.inputIdle = sessionIdle() }

        switch Policy.decide(input) {
        case .dim(let reason):
            guard ready(now) else { return current }
            var target = current
            if lid == true, let sample = openSample, let previous = sample.value,
                previous > current, previous <= 1, !Policy.matches(previous, current),
                now <= sample.at.advanced(by: .seconds(13)),
                sessionIdle() >= sample.at.duration(to: now) / .seconds(1)
            {
                target = previous
            }
            // Save before the first write, so an interrupted dim can recover.
            idleDimmedAt = lid == false ? now : nil
            let ended = lid == true ? givenBack : nil
            if let ended, ended.showsIdleLevel(current) { target = ended.level }
            saved = Saved(level: target, original: target, forLid: lid == true, idleLevel: ended?.idleLevel)
            let level = lid == true ? 0 : idleFloor
            if dim(now, from: current, to: level, initial: true) {
                log("dimmed to \(level) (\(reason); restore \(target))")
            }
        case .redim(let next):
            if let next, observed.map({ !Policy.matches($0, next) }) ?? true {
                remember(next, withInput: Policy.inputAfterClose(input), now: now)
            }
            guard ready(now) else { break }
            // The lid closed on an idle dim: the only re-dim that isn't a correction.
            let closing = lid == true && saved?.showsIdleLevel(current) == true
            let level = lid == true ? 0 : idleFloor
            if dim(now, from: current, to: level), closing, let saved {
                log("dimmed to \(level) (lid closed; restore \(saved.original))")
            }
        case .none:
            // If macOS already darkened the panel, a later rise is a new
            // level. Never replace that choice with the pre-close sample.
            openSample = nil
            if let candidate = possibleOpen, now >= candidate.at.advanced(by: .seconds(2)),
                let original = saved?.original
            {
                remember(original, withInput: candidate.withInput, now: now)
            }
            // A later zero, beyond the initial closing transition, is
            // stronger evidence than a fixed delay alone.
            stableZero = current == 0 && input.lidAge >= 2
            recovered(ownsPanel && (current == 0 || lid == false) ? .dark : .normal)
            return current
        case .restore:
            break  // handled above
        }
        return nil
    }

    private func remember(_ value: Float, withInput: Bool, now: Instant) {
        guard var record = saved else { return }
        // The OS can restore the old level a tick before the lid report.
        // Re-dim immediately, but only accept a return to the old level if
        // the lid stays closed. A different selection is stored immediately.
        if Policy.matches(value, record.original), !Policy.matches(record.level, record.original) {
            if possibleOpen == nil { possibleOpen = (now, withInput) }
            guard let candidate = possibleOpen, now >= candidate.at.advanced(by: .seconds(2)) else { return }
        }
        possibleOpen = nil
        if value != record.level { log("brightness changed while closed; restore \(value) on release") }
        record.level = value
        record.withInput = record.withInput || withInput
        saved = record
    }

    private func recordWrite(from: Float, restoring: Bool) {
        saved?.unconfirmed = Saved.Unconfirmed(
            restoring: restoring, observed: nil, from: from, writtenAt: ProcessInfo.processInfo.systemUptime)
    }

    @discardableResult private func dim(_ now: Instant, from: Float, to level: Float, initial: Bool = false) -> Bool {
        openSample = nil
        recordWrite(from: from, restoring: false)
        // Before the write: the panel may confirm it only later.
        if level > Policy.lit { saved?.idleLevel = level }
        leftover = false
        let accepted = panel.write(level)
        let actual = Policy.readBack(panel.read)
        // A closed panel must be fully dark. An idle one may round.
        if let actual, level > Policy.lit ? Policy.matches(actual, level) : actual == 0 {
            recovered(.dark)
            return true
        }
        // Drop responsibility only if the rejected first write left the
        // visible level unchanged. A partial dim still needs restoration.
        if !accepted, initial, let actual, actual > Policy.lit, Policy.matches(from, actual) { saved = nil }
        failed(now, restoring: false, observed: actual)
        return false
    }

    /// Explicit handoffs (quit, login switch, startup) bypass any retry delay.
    func restore(
        reason: String, now: Instant = .now, force: Bool = true,
        sessionIdle: () -> TimeInterval = { 0 }
    ) {
        possibleOpen = nil
        openSample = nil
        guard var record = saved else { return }
        // A partial dim is still our write. Keep its read-back when switching
        // to restore, but never wait for the dim retry deadline.
        if failure?.restoring == false { failure = nil }
        guard force || ready(now) else { return }
        switch Policy.finishRestore(
            read: panel.read, saved: record.level, idle: !record.forLid && !leftover, idleLevel: record.idleLevel,
            beforeAdjustment: record.original,
            retrying: record.unconfirmed?.observed,
            interrupted: record.unconfirmed?.interruptedRange(target: record.level, idle: sessionIdle),
            willWrite: { self.recordWrite(from: $0, restoring: true) }, write: panel.write)
        {
        case .done:
            if record.idleLevel != nil {
                record.unconfirmed = nil
                givenBack = record
            }
            saved = nil
            idleDimmedAt = nil
            stableZero = false
            recovered(.normal)
            log("released panel (\(reason))")
        case .retry(let observed):
            failed(now, restoring: true, observed: observed)
        }
    }

    private func ready(_ now: Instant) -> Bool {
        failure.map { now >= $0.retryAt } ?? true
    }

    private func failed(_ now: Instant, restoring: Bool, observed: Float? = nil) {
        if failure == nil {
            let value = observed.map(String.init(describing:)) ?? "unknown"
            log("brightness \(restoring ? "restore" : "dim") unconfirmed (read \(value)); retrying")
        }
        let count = (failure?.count ?? 0) + 1
        let delay = count > 3 ? 5 : 1 << (count - 1)
        let valid = observed.flatMap { (0...1).contains($0) ? $0 : nil }
        if valid != nil || saved?.unconfirmed == nil {
            saved?.unconfirmed = Saved.Unconfirmed(restoring: restoring, observed: valid)
        }
        failure = (restoring, count, now.advanced(by: .seconds(delay)))
        state = .retrying
    }

    private func recovered(_ next: State) {
        if let failure { log("brightness control recovered after \(failure.count) failed attempts") }
        failure = nil
        if saved?.unconfirmed != nil { saved?.unconfirmed = nil }
        state = next
    }
}
