import AppKit
import ServiceManagement

let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

/// Connects the parts: readings go in, one snapshot for the windows comes out,
/// and each command goes to whoever carries it out.
final class AppModel {
    private enum Work { case installing, quitting }
    /// What is traced once it changes.
    private struct Around: Equatable {
        let lidClosed: Bool?
        let power: String
        let externalDisplays, wakes: Int
    }

    private let monitor = StatusMonitor()
    private let screen = ScreenController()
    private let updates = UpdateController()
    private let preferences = Preferences()
    private lazy var wifi = WiFiKeeper(preferences)
    private var notices = Notices()
    private var timeUp = TimeUp()
    private var trace = Trace<Around>()
    private var options = Options() {
        didSet {
            preferences.options = options
            updates.mode = options.updates
        }
    }
    /// CLI calls run one at a time, in the order they were made.
    private let cli = DispatchQueue(label: "io.github.jukqaz.lidward.cli")

    private lazy var clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    private var live = false
    private var work: Work? {
        didSet { monitor.replacing = work == .installing }
    }
    private var pending = PendingChoice()
    private var loginEnabled = false
    private var noticesAllowed = true
    private var screenLock: ScreenLock.Answer?
    private var activity: (others: [String]?, recent: LogEvent.ReadResult?) = ([], nil)
    private var activityDue: ContinuousClock.Instant?

    var changed: ((MenuSnapshot) -> Void)?
    var busy: Bool { work != nil || updates.replacing }
    var installed: Bool { status.installed }
    private var status: DaemonStatus { monitor.status }
    /// The status with a choice the service hasn’t reported yet.
    private var shown: DaemonStatus { pending.shown(over: status) }

    // MARK: Lifecycle

    func start(inheriting saved: BrightnessSession.Saved?) {
        live = true
        monitor.changed = { [weak self] in self?.statusChanged() }
        monitor.watch()
        monitor.reload()
        preferences.removeLeftovers()
        options = preferences.options
        AppLog.note(
            "app_start", "the app started", .info,
            [
                "version": appVersion, "pid": Int(getpid()), "options": String(describing: options),
                "external": screen.externalDisplays,
            ])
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
            AppLog.note("app_quit", self.updates.handedOff ? "handed over to the new version" : "the app quit")
            self.wifi.stop()
            guard !self.updates.handedOff else { return }
            self.screen.restore(reason: "quit")
        }
        // Back from System Settings, the answer may be another one.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            if self?.settingsPane != nil { self?.readPermissions() }
        }
        clock.tolerance = 0.1
        RunLoop.main.add(clock, forMode: .common)
        if status.running { askForNotices() }
        refresh()
    }

    private func tick() {
        // A service that went silent may have left the screen dark.
        if monitor.tick(urgent: !status.running && screen.ownsPanel) {
            statusChanged()
        } else {
            let adjusted = adjustScreen()
            announce()
            let counting = options.countdown && status.choice.until != nil
            if adjusted || panelVisible || settingsPane != nil || counting { publish() }
        }
        followChange()
        wifi.tick(after: options.wifiMinutes, needed: screen.onConsole && status.holding && status.lidClosed == true)
        if screen.onConsole { updates.tick() }
        if let activityDue, .now >= activityDue { loadActivity() }
    }

    private func statusChanged() {
        _ = adjustScreen()
        followChange()
        announce()
        publish()
    }

    /// The service logs what changed. This adds how the Mac is right after it.
    private func followChange() {
        let around = Around(
            lidClosed: status.lidClosed, power: status.power, externalDisplays: screen.externalDisplays,
            wakes: screen.wakes)
        guard status.running, screen.onConsole, let seconds = trace.due(around) else { return }
        var seen = screen.seen
        seen["lid"] = status.lidClosed.map { $0 ? "closed" : "open" }
        seen["power"] = status.power
        seen["phase"] = status.phase
        seen["sleep_disabled"] = status.sleepDisabled
        seen["display_held"] = status.displayHeld
        seen["clamshell_sleeps"] = status.clamshellSleeps
        seen["pct"] = status.battery
        seen["charging"] = status.charging
        seen["celsius"] = status.celsius
        DispatchQueue.global(qos: .utility).async { [seen] in
            var seen = seen
            seen["watts"] = LidwardCLI.adapterWatts()
            AppLog.note("trace", "\(seconds) s after a change", .info, ["after_s": seconds, "seen": seen])
        }
    }

    private func announce() {
        let news = notices.next(status, options)
        if !panelVisible { news.forEach(Notifier.show) }
        guard timeUp.happened(status) else { return }
        let idle = ScreenController.idle()
        // Someone at the Mac doesn't want it to go dark.
        let away = screen.onConsole && idle >= 60
        AppLog.note(
            "time_up", "the chosen time is over", .info,
            ["then": options.ending.rawValue, "away": away, "idle_s": Int(idle)])
        if away { end(options.ending) }
    }

    private func end(_ ending: Ending) {
        guard ending != .nothing else { return }
        run {
            LidwardCLI.exec("/usr/bin/pmset", [ending == .sleep ? "sleepnow" : "displaysleepnow"], timeout: 10)
        } then: { result in
            if !result.ok { AppLog.note("time_up", "\(ending.rawValue) failed: \(result.output)", .error) }
        }
    }

    private func adjustScreen() -> Bool {
        screen.tick(status, options, replacingService: work == .installing)
    }

    /// Reads everything again, also what macOS doesn't announce.
    func refresh() {
        guard live else { return }
        monitor.reload()
        loginEnabled = SMAppService.mainApp.status == .enabled
        if status.running { cli.async { LidwardCLI.register() } }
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
            readPermissions()
        }
    }

    /// What the user can change in System Settings.
    private func readPermissions() {
        loginEnabled = SMAppService.mainApp.status == .enabled
        Notifier.allowed { [weak self] in self?.setNoticesAllowed($0) }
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
        if let until = shown.choice.until, let left = shown.secondsLeft() {
            // Right after the next second is over, so that none is skipped.
            clock.fireDate = until.addingTimeInterval(1.02 - Double(left))
        }
        changed(
            MenuSnapshot(
                status: shown, secondsLeft: shown.secondsLeft(), panel: screen.state,
                brightnessAvailable: screen.available, lastTime: preferences.lastTime, options: options,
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
        case .on(.power):
            var choice = byPower
            choice.onPower = true
            choose(choice, now: ["--on-power", "on"])
        case .on(.minutes(let minutes)):
            var choice = shown.choice
            choice.until = minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil
            choice.unlimited = minutes == 0
            if choose(choice) { preferences.lastTime = minutes }
        case .off:
            if status.canOnlyTurnOff { turnOffOlder() } else { choose(byPower, now: ["--for", "off"]) }
        case .choose(let choice): choose(choice)
        case .set(let options): apply(options)
        case .open(let pane): pane.open()
        case .login(let on): setLogin(on)
        case .update: updates.action()
        case .service: installService()
        case .export: exportLog()
        case .quit: quit()
        case .settings: break  // The app delegate owns the windows.
        }
        publish()
    }

    /// Without what was turned on by hand.
    private var byPower: Choice {
        var choice = shown.choice
        (choice.until, choice.unlimited) = (nil, false)
        return choice
    }

    /// Runs a CLI call off the main thread and returns to it with the answer.
    private func run(_ call: @escaping () -> LidwardCLI.Result, then done: @escaping (LidwardCLI.Result) -> Void) {
        cli.async {
            let result = call()
            DispatchQueue.main.async { done(result) }
        }
    }

    private func save(_ arguments: [String], older: Bool = false, then done: @escaping (LidwardCLI.Result) -> Void) {
        run {
            LidwardCLI.set(arguments, older: older)
        } then: { result in
            let choice = arguments.joined(separator: " ")
            AppLog.note("choice", result.ok ? choice : "\(choice): \(result.output)", result.ok ? .info : .error)
            done(result)
        }
    }

    /// Changes what keeps the Mac awake. False if the user refused.
    @discardableResult private func choose(_ choice: Choice, now: [String] = []) -> Bool {
        let current = shown
        guard current.canChoose else { return false }
        let after = current.after(choice, now: now)
        let ends = status.holding && !after.wanted
        // The timer goes on during the question, so nothing may change before.
        if status.holding, status.sleepsAtOnce, !after.keepsAwake {
            // The windows show it, so that cancelling visibly puts it back.
            pending.set(choice, muted: after.powerMuted)
            publish()
            guard Dialogs.confirmSleep() else {
                AppLog.note("choice", "cancelled, because the Mac would sleep")
                pending.clear()
                return false
            }
        }
        var arguments = choice.arguments(from: current.choice)
        // Also without the wait after a power cut.
        for extra in [now, ends ? ["--for", "off"] : []] where !extra.isEmpty && !arguments.contains(extra[0]) {
            arguments += extra
        }
        guard !arguments.isEmpty else { return true }
        pending.set(choice, muted: after.powerMuted)
        save(arguments) { result in
            if !result.ok { self.pending.clear() }
            self.refresh()
            if !result.ok { Dialogs.notSaved() }
        }
        return true
    }

    /// The same for a service that waits for its update.
    private func turnOffOlder() {
        guard !status.sleepsAtOnce || Dialogs.confirmSleep() else {
            AppLog.note("choice", "cancelled, because the Mac would sleep")
            return
        }
        save(["--for", "off"], older: true) { result in
            self.refresh()
            if !result.ok { Dialogs.notSaved() }
        }
    }

    private func apply(_ next: Options) {
        let previous = options
        guard next != previous else { return }
        options = next
        AppLog.note("options", String(describing: next))
        if next.alerts != previous.alerts { askForNotices() }
    }

    private func exportLog() {
        guard let file = Dialogs.askWhere(LogExport.fileName) else { return }
        let (external, seen) = (screen.externalDisplays, screen.seen)
        // It takes seconds and only reads, so no choice waits for it.
        DispatchQueue.global(qos: .userInitiated).async { [seen] in
            let status = try? JSONSerialization.jsonObject(with: Data(LidwardCLI.status().output.utf8))
            // The last line of what is exported.
            AppLog.note(
                "export", "the log was exported", .info,
                [
                    "version": appVersion, "macos": ProcessInfo.processInfo.operatingSystemVersionString,
                    "external": external, "seen": seen, "watts": LidwardCLI.adapterWatts() ?? 0,
                    "status": status ?? "unknown", "sleep_settings": LidwardCLI.sleepSettings(),
                ])
            let slept = LidwardCLI.exec("/usr/bin/pmset", ["-g", "log"])
            let since = Date(timeIntervalSinceNow: -Double(LidwardCLI.logDays) * 86_400)
            let text = LogExport.text(LidwardCLI.logs().output, macOS: slept.output, since: since)
            let saved = (try? Data(text.utf8).write(to: file)) != nil
            DispatchQueue.main.async {
                guard saved else { return Dialogs.notExported() }
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
    }

    private func quit() {
        let older = status.canOnlyTurnOff
        guard older || (status.canChoose && (status.holding || shown.keepsAwake)) else {
            NSApp.terminate(nil)
            return
        }
        switch Dialogs.askLeaving(status, options.ending) {
        case .stay: break
        case .keep: NSApp.terminate(nil)
        case .turnOff:
            work = .quitting
            save(["--for", "off"], older: older) { result in
                self.work = nil
                if result.ok {
                    NSApp.terminate(nil)
                } else {
                    self.publish()
                    Dialogs.notSaved()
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
        run(LidwardCLI.install) { result in
            self.work = nil
            self.refresh()
            AppLog.note(
                "service_install", result.ok ? "installed" : result.output,
                result.ok || result.cancelled ? .info : .error)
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

    // MARK: Permissions

    private func setLogin(_ on: Bool) {
        let item = SMAppService.mainApp
        do {
            if !on {
                if item.status == .enabled { try item.unregister() }
            } else if item.status != .enabled {
                if item.status != .requiresApproval { try item.register() }
                if item.status == .requiresApproval {
                    Dialogs.allowInSettings(
                        tr("로그인 시 실행 허용 필요", "Allow Lidward to open at login"),
                        tr("시스템 설정 › 로그인 항목에서 Lidward를 켜세요.", "Turn on Lidward in System Settings › Login Items."),
                        open: SMAppService.openSystemSettingsLoginItems)
                }
            }
        } catch {
            AppLog.note("login", error.localizedDescription, .error)
            Dialogs.notSaved()
        }
        loginEnabled = item.status == .enabled
    }

    /// macOS asks once. After a refusal the settings show the way back.
    private func askForNotices() {
        guard options.alerts.isOn else { return }
        Notifier.request { [weak self] in self?.setNoticesAllowed($0) }
    }

    private func setNoticesAllowed(_ allowed: Bool) {
        noticesAllowed = allowed
        publish()
    }
}
