import AppKit
import ServiceManagement
import System
import os

let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

final class AppModel {
    private let defaults = UserDefaults.standard
    private var status = DaemonStatus()
    private var recent: LogEvent.ReadResult?
    private var loadingActivity = false
    private var working: MenuCommand?
    private var manualCheck = false
    /// A choice the service hasn't reported back yet.
    private var requested: (choice: Choice, deadline: ContinuousClock.Instant)?
    private var idleMinutes: Int {
        let minutes = defaults.object(forKey: "idleDimMinutes") as? Int ?? 5
        return MenuSnapshot.delays.contains(minutes) || minutes == 30 ? minutes : 5
    }
    var changed: ((MenuSnapshot) -> Void)?
    var busy: Bool { working != nil || updates.replacing }

    private let brightness = Brightness()
    private lazy var dimmer = BrightnessSession(panel: brightness) { [logger] message in
        logger.notice("\(message, privacy: .public)")
    }
    private var live = false
    private var menuVisible = false
    private var loginEnabled = SMAppService.mainApp.status == .enabled
    private let updates = UpdateController()
    private var lastLoad = ContinuousClock.now
    /// This login session is on the physical display. Fast user switching
    /// posts a notification, so it isn't asked every second.
    private var onConsole = AppModel.sessionOnConsole()
    private static let operations = Logger(subsystem: "io.github.jukqaz.lidward.app", category: "operations")
    private let logger = Logger(subsystem: "io.github.jukqaz.lidward.app", category: "brightness")
    private var watcher: DispatchSourceFileSystemObject?
    /// CLI calls run one at a time, in the order they were made.
    private let cli = DispatchQueue(label: "io.github.jukqaz.lidward.cli")
    /// Looking for agents reads many files, so it never delays a choice.
    private let agents = DispatchQueue(label: "io.github.jukqaz.lidward.agents", qos: .utility)
    /// When to look for agents again, or `nil` while looking.
    private var agentCheck: ContinuousClock.Instant? = .now
    /// Keeps the checks on time while no window is open.
    private var watching: NSObjectProtocol?
    /// Counts battery choices, so a slow look for agents can't undo a later one.
    private var turn = 0
    /// A task already used the battery choice. Remembered, because the task
    /// may end while the app is closed or the Mac sleeps.
    private var taskSeen: Bool {
        get { defaults.bool(forKey: "batteryTaskSeen") }
        set { if newValue != taskSeen { defaults.set(newValue, forKey: "batteryTaskSeen") } }
    }

    private struct Choice {
        var conditions: [String]
        var until: Date?
        var floor: Int

        init(_ s: DaemonStatus) { (conditions, until, floor) = (s.conditions, s.until, s.floor) }

        func matches(_ s: DaemonStatus) -> Bool {
            let gap = (until?.timeIntervalSince1970 ?? 0) - (s.until?.timeIntervalSince1970 ?? 0)
            return Set(conditions) == Set(s.conditions) && floor == s.floor && abs(gap) < 10
        }
    }

    /// Show a choice at once instead of a second later. The hold itself is
    /// always reported by the service.
    private var shown: DaemonStatus {
        guard let requested else { return status }
        if ContinuousClock.now >= requested.deadline || requested.choice.matches(status) {
            self.requested = nil
            return status
        }
        var s = status
        (s.conditions, s.until, s.floor) = (requested.choice.conditions, requested.choice.until, requested.choice.floor)
        return s
    }

    private func publish(sample: Float? = nil) {
        guard live, let changed else { return }
        let status = shown
        let level = menuVisible && onConsole ? (sample ?? brightness.read()) : nil
        let available = dimmer.ownsPanel || (level != nil && brightness.supported) || brightness.available
        changed(
            MenuSnapshot(
                status: status, panel: dimmer.state, brightnessAvailable: available, measuredBrightness: level,
                idleMinutes: idleMinutes, login: loginEnabled, automatic: updates.automatic,
                updateReady: updates.ready, updateBusy: updates.busy, updateTitle: updates.buttonTitle,
                updateNote: updates.appExplanation,
                adminReady: updates.canRunAdminTools, serviceAvailable: LidwardCLI.bundled != nil, busy: busy,
                recent: recent))
    }

    func start(inheriting pending: BrightnessSession.Saved? = nil) {
        guard !live else { return }
        live = true
        watchStatus()
        status = DaemonStatus.load()
        if onConsole, let pending { dimmer.inherit(pending, status: status) }
        updates.changed = { [weak self] in
            guard let self else { return }
            self.publish()
            if self.manualCheck && !self.updates.busy {
                self.manualCheck = false
                self.showUpdateResult()
            }
        }
        updates.start { [weak self] recheck in
            guard let self, self.onConsole, !self.busy, NSApp.modalWindow == nil
            else { return tr("진행 중인 작업을 기다리고 있습니다.", "Waiting for the current action.") }
            return self.updateWaitReason(recheck ? DaemonStatus.load() : self.status)
        }
        if !status.running || (status.lidClosed == false && pending == nil) {
            restore(reason: "previous run left it dimmed")
        }
        manageBrightness()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, !self.updates.handedOff else { return }
            self.restore(reason: "quit")
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) {
            [weak self] _ in
            self?.onConsole = true
            self?.refresh(force: true)
        }
        ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) {
            [weak self] _ in
            // Hand the panel back before the next user's session owns it.
            self?.restore(reason: "switched to another user")
            self?.onConsole = false
        }
    }

    private func tick() {
        let reconnecting = watcher == nil
        if reconnecting { watchStatus() }
        let due = reconnecting || (!status.running && dimmer.ownsPanel) || lastLoad.duration(to: .now) >= .seconds(15)
        let statusChanged = due && reloadStatus()
        manageBrightness(publish: statusChanged || menuVisible)
        if onConsole { updates.tick() }
        watchAgents()
    }

    /// Only while the service waits for a task.
    private func watchAgents() {
        guard status.waitsForTask else {
            if status.running { taskSeen = false }
            watching.map(ProcessInfo.processInfo.endActivity)
            watching = nil
            return
        }
        if status.spendsTask { taskSeen = true }
        if watching == nil {
            watching = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Watching for a working agent")
        }
        guard let due = agentCheck, .now >= due else { return }
        agentCheck = nil
        agents.async {
            let name = Agents.working()
            if let name { Agents.tell(name) }
            DispatchQueue.main.async {
                self.agentCheck = .now + Agents.interval
                if name == nil { self.endTask() }
            }
        }
    }

    /// The battery choice is for one task. A forgotten one could keep the Mac
    /// awake in a bag weeks later. Tried again until the service agrees.
    private func endTask() {
        guard status.waitsForTask, status.task == nil, taskSeen, requested == nil, !busy else { return }
        cli.async { _ = LidwardCLI.set(["--task", "off"]) }
    }

    private func reloadStatus() -> Bool {
        lastLoad = .now
        let current = DaemonStatus.load()
        guard current != status else { return false }
        status = current
        return true
    }

    func refresh(force: Bool = false) {
        // Heartbeats and temporary files do not imply a new panel state.
        guard live, reloadStatus() || force else { return }
        if force { loginEnabled = SMAppService.mainApp.status == .enabled }
        manageBrightness()
    }

    func menuVisibilityChanged(_ visible: Bool) {
        menuVisible = visible
        if visible { publish() }
    }

    func loadActivity() {
        guard live, !loadingActivity, !updates.replacing else { return }
        loadingActivity = true
        cli.async {
            let r = LidwardCLI.logs()
            let result = LogEvent.read(r.output, commandOK: r.ok)
            DispatchQueue.main.async {
                if !result.complete && result.events.isEmpty && self.recent?.events.isEmpty == false {
                    self.recent?.refreshFailed = true
                } else {
                    self.recent = result
                }
                self.loadingActivity = false
                self.publish()
            }
        }
    }

    /// Reload as soon as the daemon rewrites status.json (it replaces the
    /// file, so watch the folder). Re-armed by tick() if the folder goes away.
    private func watchStatus() {
        let folder = FilePath((statusPath as NSString).deletingLastPathComponent)
        guard let fd = try? FileDescriptor.open(folder, .readOnly, options: .eventOnly) else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd.rawValue, eventMask: [.write, .delete, .rename], queue: .main)
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src else { return }
            if !src.data.isDisjoint(with: [.delete, .rename]) {
                src.cancel()
                self.watcher = nil
            }
            self.refresh()
        }
        src.setCancelHandler { try? fd.close() }
        src.resume()
        watcher = src
    }

    // MARK: Brightness

    /// kCGAnyInputEventType. Imported C enums accept any raw value, so the
    /// fallback is never used.
    private static let anyInput = CGEventType(rawValue: ~0) ?? .null

    private func manageBrightness(publish always: Bool = true) {
        guard onConsole, brightness.supported || dimmer.ownsPanel else {
            if always { publish() }
            return
        }
        let previous = dimmer.state
        let sample = dimmer.tick(status: status, idleMinutes: idleMinutes, replacingService: working == .service) {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Self.anyInput)
        }
        if always || previous != dimmer.state { publish(sample: sample) }
    }

    /// This login session is the one on the physical display.
    static func sessionOnConsole() -> Bool {
        let d = CGSessionCopyCurrentDictionary() as? [String: Any]
        return d?[kCGSessionOnConsoleKey] as? Bool == true
    }

    private func restore(reason: String) {
        guard onConsole else { return }
        dimmer.restore(reason: reason) {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Self.anyInput)
        }
    }

    func perform(_ command: MenuCommand) {
        guard live, !busy else { return }
        switch command {
        case .service: installService()
        case .checkServiceVersion:
            refresh(force: true)
            let versions = status.versionLabel(appVersion: appVersion)
            let note = status.serviceVersionUnknown ? DaemonStatus.versionHelp : status.serviceAction
            Self.alert(
                tr("전원 서비스 버전", "Power Service Version"), [versions, note].compactMap { $0 }.joined(separator: "\n\n"))
        case .power(let on): choose(["--power", on ? "on" : "off"]) { $0.toggle("ac", on) }
        case .battery(let choice): chooseBattery(choice)
        case .floor(let percent): choose(["--floor", "\(percent)"]) { $0.floor = percent }
        case .idle(let minutes):
            guard status.canSetIdleDimming, MenuSnapshot.delays.contains(minutes) || minutes == idleMinutes else {
                return
            }
            defaults.set(minutes, forKey: "idleDimMinutes")
            manageBrightness()
            return
        case .login:
            toggleLogin()
            loginEnabled = SMAppService.mainApp.status == .enabled
        case .automatic:
            guard updates.ready, !updates.busy else { return }
            updates.automatic.toggle()
        case .update:
            guard updates.ready, !updates.busy else { return }
            manualCheck = true
            updates.action()
            if !updates.busy {
                manualCheck = false
                showUpdateResult()
            }
        case .logs:
            if !NSWorkspace.shared.open(URL(fileURLWithPath: logDir, isDirectory: true)) {
                Self.alert(
                    tr("로그 폴더를 열지 못했습니다", "Couldn’t open the log folder"),
                    tr("서비스 설치와 폴더 접근 권한을 확인하세요.", "Check that the service is installed and the folder is readable."))
            }
        case .restart: restart()
        case .quit: quit()
        }
        publish()
    }

    /// The service goes on without the app, which nobody would notice later.
    private func quit() {
        guard status.running, status.canChoose, status.holding || shown.keepsAwake else {
            NSApp.terminate(nil)
            return
        }
        switch Self.quitPrompt(status).runModal() {
        case .alertFirstButtonReturn: NSApp.terminate(nil)
        case .alertSecondButtonReturn:
            working = .quit
            cli.async {
                let r = LidwardCLI.set(["--power", "off", "--task", "off", "--timer", "off"])
                DispatchQueue.main.async {
                    self.working = nil
                    if r.ok { NSApp.terminate(nil) } else { self.failed(r) }
                }
            }
        default: break
        }
    }

    static func quitPrompt(_ status: DaemonStatus) -> NSAlert {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = tr("종료해도 Mac은 계속 켜져 있습니다", "Your Mac stays on after Lidward quits")
        var text = [
            tr(
                "전원 서비스가 따로 동작합니다. 잠자기를 허용한 뒤 다시 켜 두려면 Lidward를 열어 ‘충전 중’에서 고르세요.",
                "The power service keeps running. To stay on again after allowing sleep, open Lidward and choose under “Charger”."
            )
        ]
        if status.conditions.contains("task") {
            text.append(
                tr(
                    "종료하면 Claude Code와 Codex가 일하는지 알 수 없어 배터리에서는 도중에 잠들 수 있습니다.",
                    "Only the open app can tell when Claude Code or Codex works, so on battery your Mac may sleep midway."
                ))
        }
        if status.lidClosed == true {
            text.append(
                tr(
                    "덮개가 닫혀 있어 잠자기를 허용하면 바로 잠들고 원격 연결이 끊깁니다.",
                    "The lid is closed, so allowing sleep takes effect at once and disconnects a remote session."))
        }
        a.informativeText = text.joined(separator: "\n\n")
        a.addButton(withTitle: tr("켜 둔 채 종료", "Quit and Stay On"))
        a.addButton(withTitle: tr("잠자기 허용하고 종료", "Allow Sleep and Quit"))
        a.addButton(withTitle: tr("취소", "Cancel")).keyEquivalent = "\u{1b}"
        return a
    }

    private func showUpdateResult() {
        Self.alert(
            tr("Lidward 업데이트", "Lidward Update"), "\(updates.message)\n\n\(status.versionLabel(appVersion: appVersion))"
        )
    }

    private func chooseBattery(_ choice: BatteryChoice) {
        turn += 1
        switch choice {
        case .sleep:
            choose(["--task", "off", "--timer", "off"]) {
                $0.toggle("task", false)
                $0.toggle("timer", false)
            }
        case .minutes(let minutes):
            choose(["--task", "off", "--timer", "\(minutes)m"]) {
                $0.toggle("task", false)
                $0.toggle("timer", true)
                $0.until = Date().addingTimeInterval(Double(minutes) * 60)
            }
        case .task:
            // Look first, so the service sees the agent together with the choice.
            agents.async { [turn] in
                let name = Agents.working()
                if let name { Agents.tell(name) }
                DispatchQueue.main.async {
                    guard turn == self.turn, !self.busy else { return }
                    self.taskSeen = false
                    self.choose(["--task", "on", "--timer", "off"]) {
                        $0.toggle("timer", false)
                        $0.toggle("task", true)
                        $0.task = name ?? $0.task
                    }
                    self.publish()
                }
            }
        }
    }

    /// Save a condition through the CLI, off the main thread.
    private func choose(_ arguments: [String], _ edit: (inout DaemonStatus) -> Void) {
        var wanted = shown
        guard wanted.canChoose else { return }
        edit(&wanted)
        // With the lid closed this Mac sleeps at once and drops a remote session.
        if status.holding, status.lidClosed == true, !wanted.keepsAwake, !Self.confirmSleep() { return }
        requested = (Choice(wanted), .now.advanced(by: .seconds(5)))
        cli.async {
            let r = LidwardCLI.set(arguments)
            DispatchQueue.main.async {
                self.refresh(force: true)
                if !r.ok { self.failed(r) }
            }
        }
    }

    private func failed(_ r: LidwardCLI.Result) {
        requested = nil
        publish()
        Self.alert(
            tr("설정을 바꾸지 못했습니다", "Couldn’t change the setting"),
            tr("이 Mac의 관리자 계정에서만 바꿀 수 있습니다.", "Only administrators of this Mac can change it."), log: r.output)
    }

    private static func confirmSleep() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = tr("이대로 바꾸면 Mac이 바로 잠듭니다", "Your Mac will sleep right away")
        a.informativeText = tr(
            "덮개가 닫혀 있고 켜 둘 이유가 남지 않습니다. 원격으로 접속 중이면 연결이 끊깁니다.",
            "The lid is closed and nothing else will keep it on. A remote session will disconnect.")
        a.addButton(withTitle: tr("계속 켜 두기", "Keep On"))
        a.addButton(withTitle: tr("바꾸고 잠자기", "Change and Sleep")).hasDestructiveAction = true
        return a.runModal() == .alertSecondButtonReturn
    }

    private func toggleLogin() {
        let item = SMAppService.mainApp
        do {
            if item.status == .enabled {
                try item.unregister()
            } else {
                if item.status != .requiresApproval { try item.register() }
                if item.status == .requiresApproval {
                    Self.alert(
                        tr("로그인 시 실행 승인 필요", "Allow Lidward to open at login"),
                        tr(
                            "시스템 설정의 ‘로그인 항목 및 확장 프로그램’에서 Lidward를 허용하세요.",
                            "Turn on Lidward in System Settings under Login Items & Extensions."))
                }
            }
        } catch {
            Self.alert(
                tr("로그인 시 실행을 바꾸지 못했습니다", "Couldn’t change Open at Login"),
                tr("시스템 설정에서 로그인 항목을 확인하세요.", "Check Login Items in System Settings."),
                log: error.localizedDescription)
        }
    }

    private func updateWaitReason(_ current: DaemonStatus, service: Bool = false) -> String? {
        if let reason = service ? current.serviceWaitReason : current.updateWaitReason { return reason }
        return dimmer.canHandOff(lidClosed: current.lidClosed)
            ? nil : tr("화면 밝기 조절을 마칠 때까지 기다리고 있습니다.", "Waiting for the screen brightness to settle.")
    }

    private func installService() {
        guard onConsole, updates.canRunAdminTools, LidwardCLI.bundled != nil else { return }
        refresh(force: true)
        guard let action = status.serviceAction else { return }
        if status.running, let reason = updateWaitReason(status, service: true) {
            Self.alert(action, reason)
            return
        }
        working = .service
        cli.async {
            let r = LidwardCLI.install()
            DispatchQueue.main.async {
                self.working = nil
                self.refresh(force: true)
                guard !r.cancelled else { return }
                if !r.ok {
                    Self.alert(
                        tr("서비스를 설치하지 못했습니다", "Couldn’t install the service"),
                        tr(
                            "전원 연결과 잠자기 방지 상태를 확인한 뒤 관리자 권한으로 다시 시도하세요.",
                            "Connect power, check that your Mac isn’t kept awake by another app, and try again as an administrator."
                        ), log: r.output)
                } else if !self.status.running || self.status.needsServiceUpdate || self.status.serviceVersionUnknown {
                    Self.alert(
                        tr("서비스 응답을 확인하고 있습니다", "Waiting for the service"),
                        tr("잠시 후 메뉴 막대에서 상태를 확인하세요.", "Check the menu bar again in a moment."))
                }
            }
        }
    }

    private func restart() {
        guard onConsole, updates.canRunAdminTools else { return }
        working = .restart
        Task { @MainActor in
            defer {
                working = nil
                publish()
            }
            let state = await Task.detached { FileVault.read() }.value
            guard onConsole else { return }
            switch state {
            case .supported:
                do {
                    guard let process = try FileVaultRestart.request() else { return }
                    let accepted = await Task.detached { FileVaultRestart.run(process) }.value
                    if !accepted && onConsole {
                        Self.alert(
                            tr("재시동을 확인할 수 없습니다", "The restart wasn’t accepted"),
                            tr(
                                "현재 계정의 관리자 권한과 FileVault 잠금 해제 권한, 로그인 암호를 확인하세요.",
                                "Check the password, and that this account is an administrator that can unlock FileVault."
                            ))
                    }
                } catch {
                    Self.alert(
                        tr("재시동하지 않았습니다", "Your Mac didn’t restart"),
                        tr("로그인 암호를 전달할 수 없습니다.", "The password couldn’t be used."))
                }
            case .off:
                Self.alert(
                    tr("FileVault가 꺼져 있습니다", "FileVault is off"),
                    tr("Apple 메뉴에서 일반 재시동을 사용할 수 있습니다.", "Use Restart in the Apple menu."))
            case .unsupported:
                Self.alert(
                    tr("이 Mac은 인증 재시동을 지원하지 않습니다", "This Mac can’t restart this way"),
                    tr("Apple 메뉴에서 일반 재시동을 사용하세요.", "Use Restart in the Apple menu."))
            case .unavailable:
                Self.alert(
                    tr("FileVault 상태 확인 실패", "Couldn’t check FileVault"), tr("잠시 후 다시 시도하세요.", "Try again shortly."))
            }
        }
    }

    static func alert(_ title: String, _ text: String, log: String? = nil) {
        if let log { operations.error("\(title, privacy: .public): \(log, privacy: .private)") }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = String(text.prefix(4000))
        a.runModal()
    }
}
