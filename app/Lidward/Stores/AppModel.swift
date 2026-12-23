import AppKit
import ServiceManagement

let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

/// Connects the parts: readings go in, one snapshot for the windows comes out,
/// and each command goes to whoever carries it out.
final class AppModel {
    private enum Work { case installing, restarting, quitting }

    private let monitor = StatusMonitor()
    private let screen = ScreenController()
    private let updates = UpdateController()
    private let preferences = Preferences()
    private lazy var wifi = WiFiKeeper(preferences)
    private lazy var watcher = TriggerWatcher(preferences)
    private var syncedAt = ContinuousClock.now
    private var notices = Notices()
    private var options = Options() {
        didSet {
            preferences.options = options
            updates.mode = options.updates
        }
    }
    /// Options that wait for an answer to a question. Only the windows see them.
    private var asking: Options?
    /// CLI calls run one at a time, in the order they were made.
    private let cli = DispatchQueue(label: "io.github.jukqaz.lidward.cli")

    private var live = false
    private var work: Work?
    private var pending = PendingChoice()
    private var loginEnabled = false
    private var noticesAllowed = true
    private var screenLock: ScreenLock.Answer?
    private var activity: (others: [String]?, recent: LogEvent.ReadResult?) = ([], nil)
    private var activityDue: ContinuousClock.Instant?
    /// App Nap would let the answers to the service run out.
    private var watching: NSObjectProtocol?

    var changed: ((MenuSnapshot) -> Void)?
    var busy: Bool { work != nil || updates.replacing }
    private var status: DaemonStatus { monitor.status }
    /// The status with a choice the service hasn’t reported yet.
    private var shown: DaemonStatus {
        named(pending.shown(over: status))
    }
    /// With the names of the triggers that are met.
    private func named(_ status: DaemonStatus) -> DaemonStatus {
        var s = status
        let met = s.choice.others ? watcher.met(options.triggers, s) : []
        s.met = !met.isEmpty
        let power = s.choice.onPower && !s.powerMuted && s.power == "AC" ? [Trigger.Condition.power.title] : []
        s.triggers = power + met.map(\.title)
        return s
    }

    // MARK: Lifecycle

    func start(inheriting saved: BrightnessSession.Saved? = nil) {
        guard !live else { return }
        live = true
        monitor.changed = { [weak self] in self?.statusChanged() }
        monitor.watch()
        monitor.reload()
        preferences.keepEarlierDefaults(used: status.installed)
        options = preferences.options
        screen.returned = { [weak self] in self?.refresh() }
        if let saved { screen.inherit(saved, status: status) }
        if !status.running || (status.lidClosed == false && saved == nil) {
            screen.restore(reason: "previous run left it dimmed")
        }
        wifi.start()
        updates.changed = { [weak self] in self?.publish() }
        updates.start { [weak self] recheck in
            guard let self, self.screen.onConsole, !self.busy, NSApp.modalWindow == nil,
                !NSApp.windows.contains(where: { $0.attachedSheet != nil })
            else { return tr("진행 중인 작업을 기다리는 중", "Waiting for another action") }
            return self.waitReason(recheck ? DaemonStatus.load() : self.status, \.updateWaitReason)
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.wifi.stop()
            guard !self.updates.handedOff else { return }
            self.screen.restore(reason: "quit")
        }
        // Back from System Settings, the answer may be another one.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            if self?.settingsPane != nil { self?.readScreenLock() }
        }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        if status.running { askForNotices() }
        refresh()
    }

    private func tick() {
        // A service that went silent may have left the screen dark.
        if monitor.tick(urgent: !status.running && screen.ownsPanel) {
            statusChanged()
        } else if adjustScreen() || panelVisible || status.choice.until != nil {
            announce()
            publish()
        }
        let closed = status.lidClosed == true || !options.wifiClosedOnly
        wifi.tick(options, needed: screen.onConsole && status.holding && closed)
        if screen.onConsole {
            updates.tick()
            reportTriggers()
        } else {
            watcher.pause()
        }
        if let activityDue, .now >= activityDue { loadActivity() }
    }

    private func reportTriggers() {
        // Nothing may follow the “off” that comes before quitting.
        guard work != .quitting else { return }
        if let answer = watcher.tick(options.triggers, status) { send(answer) { _ in self.watcher.failed() } }
        // Another account of this Mac may have chosen otherwise. What its
        // triggers still keep on ends first.
        let kept = status.met || (status.holding && status.reason == "trigger")
        if status.canChoose, status.settingsError == nil, status.choice.others != options.watches,
            options.watches || !kept, syncedAt.duration(to: .now) >= .seconds(60)
        {
            syncedAt = .now
            let met = options.watches && !watcher.met(options.triggers, status).isEmpty
            send(["--others", options.watches ? "on" : "off"] + (met ? Lease.met : []))
        }
        if options.watches, watching == nil {
            watching = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Checking triggers")
        } else if !options.watches, let watching {
            ProcessInfo.processInfo.endActivity(watching)
            self.watching = nil
        }
    }

    private func statusChanged() {
        _ = adjustScreen()
        announce()
        publish()
    }

    private func announce() {
        let news = notices.next(named(status), options)
        if !panelVisible { news.forEach(Notifier.show) }
    }

    private func adjustScreen() -> Bool {
        screen.tick(status, options, replacingService: work == .installing)
    }

    /// Reads everything again, also what macOS doesn't announce.
    func refresh() {
        guard live else { return }
        monitor.reload()
        loginEnabled = SMAppService.mainApp.status == .enabled
        statusChanged()
    }

    // MARK: Windows

    /// The countdown in the panel moves while it is open. Until then a notice
    /// stays: opening the lid can end the pause before anyone reads it.
    var panelVisible = false {
        didSet {
            guard panelVisible else { return }
            Notifier.clear()
            refresh()
        }
    }

    /// The other apps and the log are read only while they are visible.
    var settingsPane: SettingsPane? {
        didSet {
            activityDue = settingsPane == .status ? .now : nil
            guard settingsPane != nil, oldValue == nil else { return }
            refresh()
            Notifier.allowed { [weak self] in self?.setNoticesAllowed($0) }
            readScreenLock()
        }
    }

    private func readScreenLock() {
        cli.async {
            let answer = ScreenLock.read()
            DispatchQueue.main.async {
                self.screenLock = answer
                self.publish()
            }
        }
    }

    private func loadActivity() {
        activityDue = nil
        cli.async {
            let others = OtherApps.read()
            let logs = LidwardCLI.logs()
            let recent = LogEvent.read(logs.output, commandOK: logs.ok)
            DispatchQueue.main.async {
                self.activity = (others, recent)
                if self.settingsPane == .status { self.activityDue = .now + .seconds(10) }
                self.publish()
            }
        }
    }

    private func publish() {
        guard live, let changed else { return }
        let shown = shown
        changed(
            MenuSnapshot(
                status: shown, minutesLeft: shown.minutesLeft(), panel: screen.state,
                brightnessAvailable: screen.available, lastTime: preferences.lastTime, options: asking ?? options,
                screenLock: screenLock, login: loginEnabled, noticesAllowed: noticesAllowed,
                updateReady: updates.ready, updateBusy: updates.busy, updateFound: updates.found,
                updateTitle: updates.buttonTitle, updateNote: updates.note, adminReady: updates.canRunAdminTools,
                serviceAvailable: LidwardCLI.bundled != nil, busy: busy, installing: work == .installing,
                others: activity.others, recent: activity.recent))
    }

    // MARK: Commands

    func perform(_ command: MenuCommand) {
        guard live, !busy else { return }
        switch command {
        case .manual(let minutes):
            var choice = shown.choice
            choice.until = minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil
            choice.unlimited = minutes == 0
            // Triggers count again when the time is over.
            if choose(choice, muted: []) { preferences.lastTime = minutes }
        case .off:
            var choice = shown.choice
            (choice.until, choice.unlimited) = (nil, false)
            choose(choice, off: true)
        case .choose(let choice): choose(choice)
        case .set(let options): apply(options)
        case .lockSettings: ScreenLock.openSettings()
        case .noticeSettings: Notifier.openSettings()
        case .login: toggleLogin()
        case .update: updates.action()
        case .service: installService()
        case .restart: restart()
        case .quit: quit()
        case .settings: break  // The app delegate owns the windows.
        }
        publish()
    }

    /// Runs a CLI call off the main thread and returns to it with the answer.
    private func run(
        on queue: DispatchQueue? = nil, _ call: @escaping () -> LidwardCLI.Result,
        then done: @escaping (LidwardCLI.Result) -> Void
    ) {
        (queue ?? cli).async {
            let result = call()
            DispatchQueue.main.async { done(result) }
        }
    }

    /// Sends an answer or a choice. The next report shows it.
    private func send(_ arguments: [String], failed: ((String) -> Void)? = nil) {
        run {
            LidwardCLI.set(arguments)
        } then: { result in
            if !result.ok { self.pending.clear() }
            self.refresh()
            if !result.ok { failed?(result.output) }
        }
    }

    /// Changes what keeps the Mac awake: the service’s choice, the app’s
    /// options and the muted triggers together. False if the user refused.
    @discardableResult private func choose(
        _ choice: Choice, _ next: Options? = nil, muted: Set<String>? = nil, off: Bool = false
    ) -> Bool {
        let (current, old) = (shown, (options: options, muted: watcher.muted))
        let next = next ?? old.options
        func met() -> Set<String> { Set(watcher.allMet(next.triggers, status).map(\.id)) }
        guard current.canChoose else { return false }
        var after = current
        after.choice = choice
        after.choice.others = next.watches
        after.met = !off && !met().isSubset(of: muted ?? old.muted)
        after.powerMuted = off || current.powerMuted
        // The wait after a trigger goes on, unless the user changes what counts.
        let same =
            choice.manual == current.choice.manual && choice.onPower == current.choice.onPower
            && next.triggers == old.options.triggers
        let ends = off || (status.holding && !after.wanted && !same)
        // The timer goes on during the question, so nothing may change before.
        if status.holding, status.sleepsAtOnce, ends || (after.wanted && !after.keepsAwake) {
            // The windows show it, so that cancelling visibly puts it back.
            pending.set(after.choice)
            asking = next
            publish()
            defer { asking = nil }
            guard Dialogs.confirmSleep() else {
                pending.clear()
                return false
            }
        }
        // Includes what was met only during the question.
        let muted = off ? met() : muted ?? old.muted
        if next != old.options { options = next }
        watcher.muted = muted
        var arguments = after.choice.arguments(from: current.choice)
        // Also without the wait after a trigger.
        if ends, !arguments.contains("--for") { arguments = ["--for", "off"] + arguments }
        guard !arguments.isEmpty else { return true }
        pending.set(after.choice)
        syncedAt = .now
        // The service must not see new triggers as unmet, not even for a second.
        send(arguments + (after.choice.others && after.met ? Lease.met : [])) { output in
            // Unless something else was chosen since.
            if self.options == next { self.options = old.options }
            if self.watcher.muted == muted { self.watcher.muted = old.muted }
            self.publish()
            Dialogs.notSaved(output)
        }
        if choice.asksForNotice, !current.choice.asksForNotice { askForNotices() }
        return true
    }

    private func apply(_ next: Options) {
        let previous = options
        guard next != previous else { return }
        if next.triggers != previous.triggers, status.canChoose {
            // One that was just switched on or changed counts at once.
            let same = next.triggers.filter { t in previous.triggers.contains { $0.on == t.on && $0.meets(as: t) } }
            guard choose(shown.choice, next, muted: watcher.muted.intersection(same.map(\.id))) else { return }
        } else {
            options = next
        }
        if next.notifies, !previous.notifies || !noticesAllowed { askForNotices() }
    }

    private func quit() {
        guard status.canChoose, status.holding || shown.keepsAwake else {
            NSApp.terminate(nil)
            return
        }
        switch Dialogs.askLeaving(status) {
        case .stay: break
        case .keep: NSApp.terminate(nil)
        case .turnOff:
            work = .quitting
            run {
                LidwardCLI.set(["--for", "off"])
            } then: { result in
                self.work = nil
                if result.ok {
                    NSApp.terminate(nil)
                } else {
                    self.publish()
                    Dialogs.notSaved(result.output)
                }
            }
        }
    }

    // MARK: Service

    private func waitReason(_ current: DaemonStatus, _ reason: KeyPath<DaemonStatus, String?>) -> String? {
        if let reason = current[keyPath: reason] { return reason }
        return screen.canHandOff(lidClosed: current.lidClosed)
            ? nil : tr("화면 밝기를 조절하는 중", "Adjusting the screen")
    }

    private func installService() {
        guard screen.onConsole, updates.canRunAdminTools, LidwardCLI.bundled != nil else { return }
        monitor.reload()
        guard let action = status.serviceAction else { return }
        if status.running, let reason = waitReason(status, \.serviceWaitReason) {
            Dialogs.tell(action, reason)
            return
        }
        work = .installing
        // The password can take a while. Triggers are reported meanwhile.
        run(on: .global(qos: .userInitiated), LidwardCLI.install) { result in
            self.work = nil
            self.refresh()
            if result.cancelled { return }
            if !result.ok {
                Dialogs.notInstalled(result.output)
            } else if self.status.canChoose {
                self.askForNotices()
            } else {
                Dialogs.stillChecking()
            }
        }
    }

    private func restart() {
        guard screen.onConsole, updates.canRunAdminTools else { return }
        work = .restarting
        Task { @MainActor in
            await FileVaultRestart.begin()
            work = nil
            publish()
        }
    }

    // MARK: Permissions

    private func toggleLogin() {
        let item = SMAppService.mainApp
        do {
            if item.status == .enabled {
                try item.unregister()
            } else {
                if item.status != .requiresApproval { try item.register() }
                if item.status == .requiresApproval {
                    Dialogs.allowInSettings(
                        tr("로그인 시 실행 허용 필요", "Allow Lidward to open at login"),
                        tr("시스템 설정 › 로그인 항목에서 Lidward를 켜세요.", "Turn on Lidward in System Settings › Login Items."),
                        open: SMAppService.openSystemSettingsLoginItems)
                }
            }
        } catch {
            Dialogs.notSaved(error.localizedDescription)
        }
        loginEnabled = item.status == .enabled
    }

    /// macOS asks once. After a refusal the settings show the way back.
    private func askForNotices() {
        guard options.notifies || shown.choice.asksForNotice else { return }
        Notifier.request { [weak self] in self?.setNoticesAllowed($0) }
    }

    private func setNoticesAllowed(_ allowed: Bool) {
        noticesAllowed = allowed
        publish()
    }
}
