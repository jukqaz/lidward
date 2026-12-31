import AppKit
import ServiceManagement

let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

final class AppModel {
    private enum Work { case installing, quitting }
    private struct Around: Equatable {
        let lidClosed: Bool?
        let power: String
        let externalDisplays, wakes: Int
    }

    private let monitor = StatusMonitor()
    private let screen = ScreenController()
    private let updates = UpdateController()
    private let preferences = Preferences()
    private let recentLog = RecentLog()
    private lazy var wifi = WiFiKeeper(preferences)
    private lazy var sharer = LogSharer(preferences)
    private var notices = Notices()
    private var timeUp = TimeUp()
    private var cues = Cues()
    private var trace = Trace<Around>()
    private var options = Options() {
        didSet {
            preferences.options = options
            updates.mode = options.updates
        }
    }
    private let cli = DispatchQueue(label: "io.github.jukqaz.lidward.cli")

    private lazy var clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    private var live = false
    private var work: Work? {
        didSet { monitor.replacing = work == .installing }
    }
    private var pending = PendingChoice()
    private var saving = 0
    private var exporting = false
    private var preparing = false
    private var loginEnabled = false
    private var noticesAllowed = true
    private var screenLock: ScreenLock.Answer?
    private var activity: (others: [String]?, recent: LogEvent.ReadResult?) = ([], nil)
    private var activityDue: ContinuousClock.Instant?

    var changed: ((MenuSnapshot) -> Void)?
    var busy: Bool { work != nil || updates.replacing }
    var installed: Bool { status.installed }
    private var status: DaemonStatus { monitor.status }
    private var shown: DaemonStatus { pending.shown(over: status) }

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
        updates.watched = { [weak self] in self?.settingsPane != nil && NSApp.isActive }
        updates.start { [weak self] recheck in
            guard let self, self.screen.onConsole, !self.busy, self.saving == 0, NSApp.modalWindow == nil,
                !NSApp.windows.contains(where: { $0.attachedSheet != nil })
            else { return tr("Waiting for another action", "진행 중인 작업을 기다리는 중") }
            return self.waitReason(recheck ? DaemonStatus.load() : self.status, \.updateWaitReason)
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            AppLog.note("app_quit", self.updates.handedOff ? "handed over to the new version" : "the app quit")
            self.wifi.stop()
            if self.saving > 0 { self.cli.sync {} }
            guard !self.updates.handedOff else { return }
            self.screen.restore(reason: "quit")
        }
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
        if mayStart { refresh() }
        if monitor.tick(urgent: status.starting || (!status.running && screen.ownsPanel)) {
            statusChanged()
        } else {
            let adjusted = adjustScreen()
            announce()
            let counting = options.countdown && status.choice.until != nil && screen.lit
            if adjusted || panelVisible || settingsPane != nil || counting { publish() }
        }
        followChange()
        wifi.tick(after: options.wifiMinutes, needed: screen.onConsole && status.holding && status.lidClosed == true)
        if screen.onConsole { updates.tick() }
        sharer.tick()
        if let activityDue, .now >= activityDue { loadActivity() }
    }

    private func statusChanged() {
        _ = adjustScreen()
        followChange()
        announce()
        publish()
    }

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
        let plugged = status.power != "battery"
        DispatchQueue.global(qos: .utility).async { [seen] in
            var seen = seen
            if plugged { seen["watts"] = LidwardCLI.adapterWatts() }
            AppLog.note("trace", "\(seconds) s after a change", .info, ["after_s": seconds, "seen": seen])
        }
    }

    private func announce() {
        let news = notices.next(status, options)
        if !panelVisible { news.forEach(Notifier.show) }
        if let cue = cues.next(status), options.sounds, screen.onConsole { Sound.play(cue) }
        guard timeUp.happened(status) else { return }
        let idle = ScreenController.idle()
        let away = screen.onConsole && idle >= 60
        AppLog.note(
            "time_up", "the chosen time is over", .info,
            ["then": options.ending.rawValue, "away": away, "idle_s": Int(idle)])
        if away { end(options.ending) }
    }

    private func end(_ ending: Ending) {
        guard ending != .nothing else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let action = ending == .sleep ? "sleepnow" : "displaysleepnow"
            let result = LidwardCLI.exec("/usr/bin/pmset", [action], timeout: 10)
            if !result.ok { AppLog.note("time_up", "\(ending.rawValue) failed: \(result.output)", .error) }
        }
    }

    private func adjustScreen() -> Bool {
        screen.tick(status, options, replacingService: work == .installing)
    }

    private var mayStart: Bool { work == nil && screen.onConsole && LidwardCLI.stopped }

    func refresh() {
        guard live else { return }
        monitor.reload()
        if mayStart, !status.running || status.quitting, LidwardCLI.startService() {
            monitor.started = .now
            monitor.reload()
        }
        loginEnabled = SMAppService.mainApp.status == .enabled
        if status.installed { cli.async { LidwardCLI.register() } }
        statusChanged()
    }

    var panelVisible = false {
        didSet {
            guard panelVisible else { return }
            Notifier.clear()
            refresh()
        }
    }

    var settingsPane: SettingsPane? {
        didSet {
            activityDue = settingsPane == .status ? .now : nil
            guard settingsPane != nil, oldValue == nil else { return }
            refresh()
            readPermissions()
        }
    }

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
            let recent = self.recentLog.read()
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
            clock.fireDate = until.addingTimeInterval(1.02 - Double(left))
        }
        changed(
            MenuSnapshot(
                status: shown, secondsLeft: shown.secondsLeft(), panel: screen.state,
                brightnessAvailable: screen.available, lastTime: preferences.lastTime, options: options,
                screenLock: screenLock, login: loginEnabled, noticesAllowed: noticesAllowed,
                misplaced: updates.misplaced, updateReady: updates.ready, updateBusy: updates.busy,
                updatePercent: updates.percent, updateFound: updates.found,
                updateTitle: updates.buttonTitle, updateNote: updates.note, adminReady: updates.canRunAdminTools,
                serviceAvailable: LidwardCLI.bundled != nil, busy: busy, installing: work == .installing,
                exporting: exporting, canShare: sharer.available, shares: preferences.shareID != nil,
                preparing: preparing, others: activity.others, recent: activity.recent))
    }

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
        case .service:
            if status.switchedOff { SMAppService.openSystemSettingsLoginItems() } else { installService() }
        case .export: exportLog()
        case .share(let on): share(on)
        case .quit: quit()
        case .settings: break
        }
        publish()
    }

    private var byPower: Choice {
        var choice = shown.choice
        (choice.until, choice.unlimited) = (nil, false)
        return choice
    }

    private func run(_ call: @escaping () -> LidwardCLI.Result, then done: @escaping (LidwardCLI.Result) -> Void) {
        cli.async {
            let result = call()
            DispatchQueue.main.async { done(result) }
        }
    }

    private func save(_ arguments: [String], older: Bool = false, then done: @escaping (LidwardCLI.Result) -> Void) {
        saving += 1
        run {
            LidwardCLI.set(arguments, older: older)
        } then: { result in
            self.saving -= 1
            let choice = arguments.joined(separator: " ")
            AppLog.note("choice", result.ok ? choice : "\(choice): \(result.output)", result.ok ? .info : .error)
            done(result)
        }
    }

    @discardableResult private func choose(_ choice: Choice, now: [String] = []) -> Bool {
        let current = shown
        guard current.canChoose else { return false }
        let after = current.after(choice, now: now)
        let ends = status.holding && !after.wanted
        if status.holding, status.sleepsAtOnce, !after.keepsAwake {
            pending.set(choice, muted: after.powerMuted)
            publish()
            guard Dialogs.confirmSleep() else {
                AppLog.note("choice", "cancelled, because the Mac would sleep")
                pending.clear()
                return false
            }
        }
        var arguments = choice.arguments(from: current.choice)
        for extra in [now, ends ? ["--for", "off"] : []] where !extra.isEmpty && !arguments.contains(extra[0]) {
            arguments += extra
        }
        guard !arguments.isEmpty else { return true }
        pending.set(choice, muted: after.powerMuted)
        let dimming = choice.display == current.choice.display ? nil : options.idleMinutes
        save(arguments) { result in
            if !result.ok {
                self.pending.clear()
                var before = self.options
                before.idleMinutes = dimming ?? before.idleMinutes
                self.apply(before)
            }
            self.refresh()
            if !result.ok { Dialogs.notSaved() }
        }
        return true
    }

    private func turnOffOlder() {
        guard !status.holding || !status.sleepsAtOnce || Dialogs.confirmSleep() else {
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
        if next.sounds, !previous.sounds { Sound.play(.on) }
    }

    private func exportLog() {
        guard !exporting, let file = Dialogs.askWhere(LogExport.fileName) else { return }
        exporting = true
        let (external, seen) = (screen.externalDisplays, screen.seen)
        DispatchQueue.global(qos: .userInitiated).async { [seen] in
            let status = try? JSONSerialization.jsonObject(with: Data(LidwardCLI.status().output.utf8))
            AppLog.note(
                "export", "the log was exported", .info,
                [
                    "version": appVersion, "macos": ProcessInfo.processInfo.operatingSystemVersionString,
                    "external": external, "seen": seen, "watts": LidwardCLI.adapterWatts() ?? 0,
                    "status": status ?? "unknown", "sleep_settings": LidwardCLI.sleepSettings(),
                ])
            let since = Date(timeIntervalSinceNow: -Double(LidwardCLI.logDays) * 86_400)
            let (log, slept) = (LidwardCLI.logs(), LidwardCLI.exec("/usr/bin/pmset", ["-g", "log"]))
            let text = LogExport.text(log, macOS: slept, crashes: CrashReports.read(since: since), since: since)
            let saved = (try? Data(text.utf8).write(to: file)) != nil
            DispatchQueue.main.async {
                self.exporting = false
                self.publish()
                guard saved else { return Dialogs.notExported() }
                NSWorkspace.shared.activateFileViewerSelecting([file])
                if !log.ok || !slept.ok { Dialogs.partlyExported() }
            }
        }
    }

    private func share(_ on: Bool) {
        guard on else { return sharer.turn(on: false) }
        guard !preparing else { return }
        preparing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let lines = LogSharer.preview()?.reversed().map(\.line)
            DispatchQueue.main.async {
                self.preparing = false
                if let lines {
                    if Dialogs.confirmSharing(lines) { self.sharer.turn(on: true) }
                } else {
                    Dialogs.notRead()
                }
                self.publish()
            }
        }
    }

    private func quit() {
        let (asked, older) = (shown, status.canOnlyTurnOff)
        guard older || (status.canChoose && asked.asksBeforeQuitting) else {
            guard status.canChoose || status.starting else { return NSApp.terminate(nil) }
            work = .quitting
            return stopService { _ in self.leave(true) }
        }
        switch Dialogs.askLeaving(asked, options.ending) {
        case .stay: break
        case .keep: NSApp.terminate(nil)
        case .turnOff:
            guard !status.endsSession || asked.endsSession || Dialogs.confirmSleep() else { return }
            work = .quitting
            save(["--for", "off"], older: older) { result in
                guard result.ok, !older else { return self.leave(result.ok) }
                self.stopService(then: self.leave)
            }
        }
    }

    private func stopService(then done: @escaping (Bool) -> Void) {
        run(LidwardCLI.stopService) { result in
            if !result.ok { AppLog.note("service", "can't stop it: \(result.output)", .error) }
            done(result.ok)
        }
    }

    private func leave(_ done: Bool) {
        work = nil
        if done { return NSApp.terminate(nil) }
        publish()
        Dialogs.notSaved()
    }

    private func waitReason(_ current: DaemonStatus, _ reason: KeyPath<DaemonStatus, String?>) -> String? {
        if let reason = current[keyPath: reason] { return reason }
        return screen.canHandOff(lidClosed: current.lidClosed)
            ? nil : tr("Adjusting the screen", "화면 밝기를 조절하는 중")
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

    private func setLogin(_ on: Bool) {
        let item = SMAppService.mainApp
        do {
            if !on {
                if item.status == .enabled { try item.unregister() }
            } else if item.status != .enabled {
                if item.status != .requiresApproval { try item.register() }
                if item.status == .requiresApproval {
                    Dialogs.allowInSettings(
                        tr("Allow Lidward to open at login", "로그인 시 실행 허용 필요"),
                        tr("Turn on Lidward in System Settings › Login Items.", "시스템 설정 › 로그인 항목에서 Lidward를 켜세요."),
                        open: SMAppService.openSystemSettingsLoginItems)
                }
            }
        } catch {
            AppLog.note("login", error.localizedDescription, .error)
            Dialogs.notSaved()
        }
        loginEnabled = item.status == .enabled
    }

    private func askForNotices() {
        guard options.alerts.isOn else { return }
        Notifier.request { [weak self] in self?.setNoticesAllowed($0) }
    }

    private func setNoticesAllowed(_ allowed: Bool) {
        noticesAllowed = allowed
        publish()
    }
}
