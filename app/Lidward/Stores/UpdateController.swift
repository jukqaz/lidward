import AppKit
import os

/// Only the installed user app checks for updates. No credentials, network
/// requests or automatic installers run as the privileged service.
final class UpdateController {
    private let installed = Bundle.main.bundleURL
    private let key = Bundle.main.object(forInfoDictionaryKey: AppUpdate.keyName) as? String
    private let github = AppUpdate.GitHub()
    private let defaults = UserDefaults.standard
    private let logger = Logger(subsystem: "io.github.jukqaz.lidward.app", category: "updates")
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
        didSet { if busy != oldValue { changed?() } }
    }
    private(set) var message = ""
    var automatic = UserDefaults.standard.object(forKey: "automaticUpdates") as? Bool ?? true {
        didSet {
            guard oldValue != automatic else { return }
            defaults.set(automatic, forKey: "automaticUpdates")
            if let pending { showAvailable(pending, reason: waitReason?(false)) } else if automatic { tick() }
        }
    }

    /// While the app is being swapped or a rollback failed, the binary at
    /// the install path may belong to a different version.
    var canRunAdminTools: Bool { !busy && !replacing && !recoveryRequired }
    var ready: Bool { waitReason != nil && !recoveryRequired }
    var buttonTitle: String {
        guard let pending else { return tr("업데이트 확인", "Check for Updates") }
        if retryAfterRollback { return tr("\(pending.version) 다시 설치", "Reinstall \(pending.version)") }
        return automatic ? tr("다시 확인", "Check Again") : tr("\(pending.version) 업데이트", "Update to \(pending.version)")
    }
    private static var current: String { tr("앱은 최신 버전입니다.", "Lidward is up to date.") }
    private static func updated(to version: String) -> String {
        tr("\(version) 버전으로 업데이트했습니다.", "Updated to \(version).")
    }

    var appExplanation: String? {
        if !message.isEmpty { return message }
        guard !ready else { return nil }
        return key == nil
            ? tr("이 버전은 자동 업데이트를 지원하지 않습니다.", "This build doesn’t support automatic updates.")
            : tr("응용 프로그램 폴더에 설치하면 사용할 수 있습니다.", "Move Lidward to the Applications folder to use this.")
    }

    func start(waitReason: @escaping (_ recheck: Bool) -> String?) {
        guard key != nil, geteuid() != 0, Bundle.main.bundleIdentifier == AppUpdate.bundleID,
            ["/Applications/Lidward.app", NSHomeDirectory() + "/Applications/Lidward.app"].contains(installed.path)
        else { return }
        self.waitReason = waitReason
        if defaults.string(forKey: "blockedUpdate") == appVersion {
            AppUpdate.block(nil)
        }
        restoreSchedule()
    }

    private func restoreSchedule() {
        // An old installation or a manual rollback may have left a future
        // check date and a result that belongs to another app version.
        guard defaults.string(forKey: "updateCheckedVersion") == appVersion else { return }
        nextCheck = defaults.object(forKey: "nextUpdateCheck") as? Date ?? .distantPast
        if let previous = defaults.string(forKey: "updateResult") { message = previous }
    }

    func tick() {
        guard ready, !busy else { return }
        let remaining = nextCheck.timeIntervalSinceNow
        if automatic && (remaining <= 0 || remaining > 86_400) {
            check(manual: false)
        } else if let pending {
            // Only an explicit action may retry a rolled-back release.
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

    private func showAvailable(_ release: AppUpdate.Release, reason: String? = nil) {
        if retryAfterRollback {
            let note =
                reason
                ?? tr(
                    "‘\(buttonTitle)…’를 선택하면 파일을 다시 검증하고 설치합니다.",
                    "Choose “\(buttonTitle)…” to verify and install it again.")
            message = tr("이전 앱으로 복구했습니다. \(note)", "The previous version was restored. \(note)")
            return
        }
        let note =
            reason
            ?? (automatic
                ? tr("설치 준비 중입니다.", "Preparing to install.")
                : tr("설치 후 앱을 다시 엽니다.", "Lidward reopens after installing."))
        let state = automatic && reason != nil ? tr("설치 대기", "Waiting to install") : tr("새 버전", "New version")
        message = "\(state) \(release.version) · \(note)"
    }

    private func check(manual: Bool) {
        busy = true
        message = tr("새 버전을 확인하고 있습니다.", "Checking for a new version.")
        Task { @MainActor [self] in
            defer { busy = false }
            do {
                let release = try await Task.detached(priority: .utility) { [github] in try github.latest() }.value
                try consider(release, manual: manual)
                schedule(after: 86_400)
            } catch { failed(error) }
        }
    }

    private func consider(_ release: AppUpdate.Release?, manual: Bool) throws {
        pending = nil
        retryAfterRollback = false
        guard let release, try release.available(after: appVersion) else {
            message = release == nil ? tr("아직 배포된 버전이 없습니다.", "Nothing has been released yet.") : Self.current
            return
        }
        if defaults.string(forKey: "blockedUpdate") == release.version {
            guard defaults.string(forKey: "rolledBackUpdate") == release.version else {
                message = tr(
                    "설치에 실패한 \(release.version) 버전은 건너뜁니다.", "Skipping \(release.version), which failed to install.")
                return
            }
            guard manual else {
                message = tr(
                    "\(release.version) 자동 설치를 중단했습니다. ‘업데이트 확인…’에서 다시 설치할 수 있습니다.",
                    "Stopped installing \(release.version) by itself. Choose “Check for Updates…” to try again.")
                return
            }
            retryAfterRollback = true
        }
        pending = release
        showAvailable(release, reason: waitReason?(false))
    }

    private func schedule(after seconds: TimeInterval, for version: String = appVersion) {
        nextCheck = Date().addingTimeInterval(seconds)
        // An available update must be checked again on relaunch. A cached
        // sentence alone cannot resume installation.
        defaults.set(pending == nil ? nextCheck : nil, forKey: "nextUpdateCheck")
        defaults.set(pending == nil ? message : nil, forKey: "updateResult")
        defaults.set(pending == nil ? version : nil, forKey: "updateCheckedVersion")
    }

    private var retryMessage: String {
        automatic
            ? tr("Mac 상태가 바뀌어 잠시 후 다시 확인합니다.", "Your Mac’s state changed. Trying again shortly.")
            : tr("Mac 상태를 확인한 뒤 다시 시도하세요.", "Check your Mac and try again.")
    }

    private func install(_ release: AppUpdate.Release) {
        guard let key else { return }
        busy = true
        message = tr("\(release.version) 설치 파일이 안전한지 확인하고 있습니다.", "Verifying \(release.version).")
        Task { @MainActor [self] in
            do {
                let candidate = try await Task.detached(priority: .utility) { [installed, github] in
                    try AppUpdate.prepare(
                        release: release, installed: installed, current: appVersion, key: key, github: github)
                }.value
                var staging = candidate?.deletingLastPathComponent()
                defer { if let staging { NSWorkspace.shared.recycle([staging]) } }
                let reason = waitReason?(true)
                guard let candidate, reason == nil else {
                    retryInstallAfter = .now.advanced(by: .seconds(60))
                    if candidate == nil { logger.error("App replacement deferred: live state unavailable or changed") }
                    showAvailable(release, reason: reason ?? retryMessage)
                    busy = false
                    return
                }
                replacing = true
                message = tr("새 앱을 열고 있습니다.", "Opening the new version.")
                do {
                    try await AppUpdate.replace(installed: installed, candidate: candidate, version: release.version) {
                        try await AppHandoff.launch(installed, version: release.version)
                    }
                } catch AppUpdate.Failure.restore {
                    // The staging folder may contain the only copy of the old app.
                    staging = nil
                    throw AppUpdate.Failure.restore
                }
                pending = nil
                message = Self.updated(to: release.version)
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

    private func failed(_ error: Error) {
        let failure = error as? AppUpdate.Failure ?? .file
        logger.error("Update stopped: \(String(describing: error), privacy: .private)")
        pending = nil
        message = failure.message
        if failure == .restore {
            // The running process no longer matches the app on disk.
            recoveryRequired = true
            return
        }
        // A rejected release won't improve with hourly polling.
        schedule(after: failure == .network || failure == .file ? 3600 : 86_400)
    }
}

/// Launch Services still performs its normal security checks. The replacement
/// builds its UI first, but waits for the previous app to quit before polling
/// the daemon or controlling brightness.
enum AppHandoff {
    static let flag = "--update-from"

    @MainActor
    static func launch(_ installed: URL, version: String) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        config.arguments = [flag, String(getpid()), version]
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

    /// Launch Services may cache the state of an app started from Terminal.
    /// Signal 0 only tests whether this process still exists.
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
