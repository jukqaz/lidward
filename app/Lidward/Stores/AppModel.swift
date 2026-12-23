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
    /// CLI calls run one at a time, in the order they were made.
    private let cli = DispatchQueue(label: "io.github.jukqaz.lidward.cli")

    private var live = false
    private var work: Work?
    private var pending = PendingChoice()
    private var wasPaused = false
    private var loginEnabled = false
    private var notificationsAllowed = true
    private var locksAtOnce: Bool?
    private var activity: (others: [String]?, recent: LogEvent.ReadResult?) = ([], nil)
    private var activityDue: ContinuousClock.Instant?

    var changed: ((MenuSnapshot) -> Void)?
    var busy: Bool { work != nil || updates.replacing }
    private var status: DaemonStatus { monitor.status }

    // MARK: Lifecycle

    func start(inheriting saved: BrightnessSession.Saved? = nil) {
        guard !live else { return }
        live = true
        monitor.changed = { [weak self] in self?.statusChanged() }
        monitor.watch()
        monitor.reload()
        wasPaused = status.pause != nil
        screen.returned = { [weak self] in self?.refresh() }
        if let saved { screen.inherit(saved, status: status) }
        if !status.running || (status.lidClosed == false && saved == nil) {
            screen.restore(reason: "previous run left it dimmed")
        }
        wifi.start()
        updates.changed = { [weak self] in self?.publish() }
        updates.start { [weak self] recheck in
            guard let self, self.screen.onConsole, !self.busy, NSApp.modalWindow == nil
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
        if status.running { askForNotifications() }
        refresh()
    }

    private func tick() {
        // A service that went silent may have left the screen dark.
        if monitor.tick(urgent: !status.running && screen.ownsPanel) {
            statusChanged()
        } else if adjustScreen() || panelVisible || status.until != nil {
            publish()
        }
        wifi.tick(
            enabled: preferences.keepsWiFi, needed: screen.onConsole && status.holding && status.lidClosed == true)
        if screen.onConsole { updates.tick() }
        if let activityDue, .now >= activityDue { loadActivity() }
    }

    private func statusChanged() {
        _ = adjustScreen()
        // A silent service says nothing about the pause.
        if status.running {
            if let pause = status.pause, !wasPaused, !panelVisible, preferences.notifies { Notifier.paused(pause) }
            wasPaused = status.pause != nil
        }
        publish()
    }

    private func adjustScreen() -> Bool {
        screen.tick(status, preferences, replacingService: work == .installing)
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
            Notifier.allowed { [weak self] in self?.setNotificationsAllowed($0) }
            readScreenLock()
        }
    }

    private func readScreenLock() {
        cli.async {
            let immediate = ScreenLock.immediate()
            DispatchQueue.main.async {
                self.locksAtOnce = immediate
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
        let shown = pending.shown(over: status)
        changed(
            MenuSnapshot(
                status: shown, minutesLeft: shown.minutesLeft(), panel: screen.state,
                brightnessAvailable: screen.available, timerMinutes: preferences.timerMinutes,
                idleMinutes: preferences.idleMinutes, idleFloor: preferences.idleFloor,
                locksAtOnce: locksAtOnce, wifi: preferences.keepsWiFi, login: loginEnabled,
                notify: preferences.notifies && notificationsAllowed, countdown: preferences.showsCountdown,
                automatic: updates.automatic,
                updateReady: updates.ready, updateBusy: updates.busy, updateTitle: updates.buttonTitle,
                updateNote: updates.note, adminReady: updates.canRunAdminTools,
                serviceAvailable: LidwardCLI.bundled != nil, busy: busy, installing: work == .installing,
                others: activity.others, recent: activity.recent))
    }

    // MARK: Commands

    func perform(_ command: MenuCommand) {
        guard live, !busy else { return }
        switch command {
        case .mode(let mode):
            choose(["--mode", mode.rawValue]) { ($0.mode, $0.until) = (mode, nil) }
        case .timer(let minutes?):
            preferences.timerMinutes = minutes
            choose(["--timer", "\(minutes)m"]) { $0.until = Date().addingTimeInterval(Double(minutes) * 60) }
        case .timer(nil): choose(["--timer", "off"]) { $0.until = nil }
        case .floor(let percent): choose(["--floor", "\(percent)"]) { $0.floor = percent }
        case .closedHours(let hours): choose(["--closed-hours", "\(hours)"]) { $0.closedHours = hours }
        case .lockOnOpen(let on): choose(["--lock-on-open", on ? "on" : "off"]) { $0.lockOnOpen = on }
        case .lockSettings: ScreenLock.openSettings()
        case .wifi: preferences.keepsWiFi.toggle()
        case .idle(let minutes): preferences.idleMinutes = minutes
        case .idleFloor(let percent): preferences.idleFloor = percent
        case .login: toggleLogin()
        case .notify: toggleNotifications()
        case .countdown: preferences.showsCountdown.toggle()
        case .automatic: if updates.ready, !updates.busy { updates.automatic.toggle() }
        case .update: updates.action()
        case .service: installService()
        case .restart: restart()
        case .quit: quit()
        case .settings, .status: break  // The app delegate owns the windows.
        }
        publish()
    }

    /// Runs a CLI call off the main thread and returns to it with the answer.
    private func run(_ call: @escaping () -> LidwardCLI.Result, then done: @escaping (LidwardCLI.Result) -> Void) {
        cli.async {
            let result = call()
            DispatchQueue.main.async { done(result) }
        }
    }

    private func choose(_ arguments: [String], _ edit: (inout Choice) -> Void) {
        let current = pending.shown(over: status)
        guard current.canChoose else { return }
        var choice = Choice(current)
        edit(&choice)
        // Shown before any question, so that cancelling visibly puts it back.
        pending.set(choice)
        publish()
        if status.holding, status.sleepsAtOnce, !choice.applied(to: current).keepsAwake, !Dialogs.confirmSleep() {
            pending.clear()
            return
        }
        pending.set(choice)
        run {
            LidwardCLI.set(arguments)
        } then: { result in
            if !result.ok { self.pending.clear() }
            self.refresh()
            if !result.ok { Dialogs.notSaved(result.output) }
        }
    }

    private func quit() {
        let shown = pending.shown(over: status)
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
                LidwardCLI.set(["--mode", KeepMode.off.rawValue])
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
        run(LidwardCLI.install) { result in
            self.work = nil
            self.refresh()
            if result.cancelled { return }
            if !result.ok {
                Dialogs.notInstalled(result.output)
            } else if self.status.canChoose {
                self.askForNotifications()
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

    private func askForNotifications() {
        guard preferences.notifies else { return }
        Notifier.request { [weak self] in self?.setNotificationsAllowed($0) }
    }

    private func setNotificationsAllowed(_ allowed: Bool) {
        notificationsAllowed = allowed
        publish()
    }

    private func toggleNotifications() {
        preferences.notifies = !(preferences.notifies && notificationsAllowed)
        guard preferences.notifies else { return }
        Notifier.request { [weak self] allowed in
            self?.setNotificationsAllowed(allowed)
            guard !allowed else { return }
            Dialogs.allowInSettings(
                tr("알림 허용 필요", "Allow notifications"),
                tr("시스템 설정 › 알림에서 Lidward를 켜세요.", "Turn on Lidward in System Settings › Notifications."),
                open: Notifier.openSettings)
        }
    }
}
