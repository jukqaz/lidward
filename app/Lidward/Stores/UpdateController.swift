import AppKit

final class UpdateController {
    private let installed = Bundle.main.bundleURL
    private let key = Bundle.main.object(forInfoDictionaryKey: AppUpdate.keyName) as? String
    private let github = AppUpdate.GitHub()
    private let defaults = UserDefaults.standard
    private var waitReason: ((_ recheck: Bool) -> String?)?
    private var pending: AppUpdate.Release?
    private var retryAfterRollback = false
    private var nextCheck = Date.distantPast
    private var retryInstallAfter = ContinuousClock.now

    private(set) var replacing = false
    private(set) var handedOff = false
    private(set) var recoveryRequired = false
    var changed: (() -> Void)?
    private(set) var busy = false {
        didSet {
            percent = nil
            if busy != oldValue { changed?() }
        }
    }
    private(set) var message = ""
    private(set) var percent: Int?
    var watched: () -> Bool = { false }
    var mode = UpdateMode.never {
        didSet {
            guard oldValue != mode else { return }
            if let pending { showAvailable(pending, reason: waitReason?(false)) } else { tick() }
        }
    }
    private var automatic: Bool { mode == .install }
    var found: Bool { pending != nil && !automatic && !busy }

    var canRunAdminTools: Bool { !busy && !replacing && !recoveryRequired }
    var ready: Bool { waitReason != nil && !recoveryRequired }
    var buttonTitle: String {
        guard let pending else { return Words.checkForUpdates }
        if retryAfterRollback { return tr("Reinstall \(pending.version)", "\(pending.version) 다시 설치") }
        return automatic ? tr("Check Again", "다시 확인") : tr("Install \(pending.version)", "\(pending.version) 설치")
    }
    private static var language: String { tr("en", "ko") }
    private static var current: String { tr("Up to date", "최신 버전") }

    var misplaced: Bool {
        key != nil
            && !["/Applications/Lidward.app", NSHomeDirectory() + "/Applications/Lidward.app"].contains(installed.path)
    }

    var note: String? {
        if !message.isEmpty { return message }
        guard !ready else { return nil }
        return key == nil
            ? tr("This build doesn’t update itself", "업데이트를 지원하지 않는 빌드입니다")
            : tr("Move Lidward to Applications and open it again", "응용 프로그램 폴더로 옮긴 뒤 다시 여세요")
    }

    func start(waitReason: @escaping (_ recheck: Bool) -> String?) {
        guard key != nil, !misplaced, geteuid() != 0, Bundle.main.bundleIdentifier == AppUpdate.bundleID
        else { return }
        self.waitReason = waitReason
        if defaults.string(forKey: "blockedUpdate") == appVersion {
            AppUpdate.block(nil)
        }
        restoreSchedule()
    }

    private func restoreSchedule() {
        guard defaults.string(forKey: "updateCheckedVersion") == appVersion,
            defaults.string(forKey: "updateLanguage") == Self.language
        else { return }
        nextCheck = defaults.object(forKey: "nextUpdateCheck") as? Date ?? .distantPast
        if let previous = defaults.string(forKey: "updateResult") { message = previous }
    }

    func tick() {
        guard ready, !busy else { return }
        let remaining = nextCheck.timeIntervalSinceNow
        if mode != .never && (remaining <= 0 || remaining > 86_400) {
            check(manual: false)
        } else if let pending {
            let waiting = !retryAfterRollback && ContinuousClock.now < retryInstallAfter
            let attempt = automatic && !retryAfterRollback && !waiting
            let reason = waitReason?(attempt) ?? (waiting ? retryMessage : nil)
            if attempt && reason == nil { install(pending) } else { showAvailable(pending, reason: reason) }
        }
    }

    func action() {
        guard ready, !busy else { return }
        guard let release = pending, !automatic || retryAfterRollback else {
            check(manual: true)
            return
        }
        if let reason = waitReason?(true) { showAvailable(release, reason: reason) } else { install(release) }
    }

    private func showAvailable(_ release: AppUpdate.Release, reason: String?) {
        if retryAfterRollback {
            message = reason ?? AppUpdate.Failure.launch.message
            return
        }
        let found = tr("Update \(release.version) available", "업데이트 \(release.version) 있음")
        message = reason.map { "\(found). \($0)" } ?? found
    }

    private func check(manual: Bool) {
        busy = true
        message = Words.checking
        Task { @MainActor [self] in
            defer { busy = false }
            do {
                let release = try await Task.detached(priority: .utility) { [github] in try github.latest() }.value
                AppLog.note("update", "the latest version is \(release.version)")
                try consider(release, manual: manual)
                schedule(after: 86_400)
            } catch { failed(error) }
        }
    }

    private func consider(_ release: AppUpdate.Release, manual: Bool) throws {
        pending = nil
        retryAfterRollback = false
        guard try release.available(after: appVersion) else {
            message = Self.current
            return
        }
        if defaults.string(forKey: "blockedUpdate") == release.version {
            guard defaults.string(forKey: "rolledBackUpdate") == release.version else {
                message = tr(
                    "Skipping \(release.version), which failed to install", "설치에 실패한 \(release.version) 버전은 건너뜀")
                return
            }
            guard manual else {
                message = AppUpdate.Failure.launch.message
                return
            }
            retryAfterRollback = true
        }
        pending = release
        showAvailable(release, reason: waitReason?(false))
    }

    private func schedule(after seconds: TimeInterval, for version: String = appVersion) {
        nextCheck = Date().addingTimeInterval(seconds)
        defaults.set(pending == nil ? nextCheck : nil, forKey: "nextUpdateCheck")
        defaults.set(pending == nil ? message : nil, forKey: "updateResult")
        defaults.set(pending == nil ? version : nil, forKey: "updateCheckedVersion")
        defaults.set(pending == nil ? Self.language : nil, forKey: "updateLanguage")
    }

    private var retryMessage: String { tr("Trying again shortly", "잠시 후 다시 시도") }

    private func install(_ release: AppUpdate.Release) {
        guard let key else { return }
        busy = true
        downloaded(0, of: release)
        AppLog.note("update", "installing \(release.version)")
        let told = { @MainActor [self] (percent: Int) in downloaded(percent, of: release) }
        Task { @MainActor [self] in
            do {
                let candidate = try await Task.detached(priority: .utility) { [installed, github] in
                    try AppUpdate.prepare(
                        release: release, installed: installed, current: appVersion, key: key, github: github
                    ) { percent in
                        DispatchQueue.main.async { told(percent) }
                    }
                }.value
                var staging = candidate?.deletingLastPathComponent()
                defer { if let staging { try? FileManager.default.removeItem(at: staging) } }
                let reason = waitReason?(true)
                guard let candidate, reason == nil else {
                    retryInstallAfter = .now.advanced(by: .seconds(60))
                    AppLog.note("update", "postponed: \(reason ?? "power or lid unconfirmed")", .warn)
                    showAvailable(release, reason: reason ?? retryMessage)
                    busy = false
                    return
                }
                replacing = true
                do {
                    try await AppUpdate.replace(installed: installed, candidate: candidate, version: release.version) {
                        try await AppHandoff.launch(installed, version: release.version, reopen: self.watched())
                    }
                } catch AppUpdate.Failure.restore {
                    staging = nil
                    throw AppUpdate.Failure.restore
                }
                pending = nil
                message = Self.current
                schedule(after: 86_400, for: release.version)
            } catch {
                replacing = false
                if let failure = error as? AppUpdate.Failure, [.untrusted, .incompatible, .format].contains(failure) {
                    AppUpdate.block(release.version)
                }
                failed(error)
                busy = false
                return
            }
            handedOff = true
            replacing = false
            NSApp.terminate(nil)
        }
    }

    private func downloaded(_ percent: Int, of release: AppUpdate.Release) {
        self.percent = percent < 100 ? percent : nil
        message =
            percent < 100
            ? tr("Downloading \(release.version), \(percent)%", "\(release.version) 받는 중, \(percent)%")
            : tr("Installing \(release.version)", "\(release.version) 설치 중")
        changed?()
    }

    private func failed(_ error: Error) {
        let failure = error as? AppUpdate.Failure ?? .file
        AppLog.note("update", "stopped: \(error)", failure == .network ? .warn : .error)
        pending = nil
        message = failure.message
        if failure == .restore {
            recoveryRequired = true
            return
        }
        schedule(after: [.network, .file, .installed].contains(failure) ? 3600 : 86_400)
    }
}

enum AppHandoff {
    static let flag = "--update-from"
    static let reopen = "--settings"

    static func anotherCameFirst() -> Bool {
        let me = NSRunningApplication.current
        let mine = (me.launchDate ?? .distantFuture, me.processIdentifier)
        return NSRunningApplication.runningApplications(withBundleIdentifier: me.bundleIdentifier ?? "").contains {
            $0.processIdentifier != me.processIdentifier && !$0.isTerminated
                && ($0.isFinishedLaunching || ($0.launchDate ?? .distantPast, $0.processIdentifier) < mine)
        }
    }

    @MainActor
    static func launch(_ installed: URL, version: String, reopen: Bool = false) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        config.arguments = [flag, String(getpid()), version] + (reopen ? [Self.reopen] : [])
        let next = try await NSWorkspace.shared.openApplication(at: installed, configuration: config)
        guard next.processIdentifier != getpid(), next.bundleIdentifier == Bundle.main.bundleIdentifier,
            next.bundleURL?.standardizedFileURL == installed.standardizedFileURL
        else { throw AppUpdate.Failure.launch }
        for _ in 0..<80 {
            if hasExited(next) { throw AppUpdate.Failure.launch }
            if next.isFinishedLaunching {
                try await Task.sleep(for: .seconds(1))
                guard !hasExited(next) else { throw AppUpdate.Failure.launch }
                return
            }
            try await Task.sleep(for: .milliseconds(125))
        }
        next.terminate()
        throw AppUpdate.Failure.launch
    }

    private static func hasExited(_ app: NSRunningApplication) -> Bool {
        let pid = app.processIdentifier
        return pid <= 0 || (kill(pid, 0) != 0 && errno == ESRCH) || app.isTerminated
    }

    static func predecessor() -> NSRunningApplication? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag) else { return nil }
        guard args.indices.contains(i + 2), args[i + 2] == appVersion,
            let pid = Int32(args[i + 1]), pid > 0, pid != getpid(),
            let old = NSRunningApplication(processIdentifier: pid), !old.isTerminated,
            old.bundleIdentifier == Bundle.main.bundleIdentifier
        else { exit(1) }
        return old
    }

    @MainActor
    static func wait(for previous: NSRunningApplication, start: @escaping () -> Void) async {
        for _ in 0..<160 {
            if hasExited(previous) {
                start()
                return
            }
            try? await Task.sleep(for: .milliseconds(125))
        }
        NSApp.terminate(nil)
    }
}
