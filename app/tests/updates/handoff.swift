// Run with app/tests/handoff.sh in a logged-in macOS session. These two
// accessory apps have a per-run ID, no URL handlers, no daemon and no GUI.
import AppKit

let info = Bundle.main.infoDictionary!
let appVersion = info["CFBundleShortVersionString"] as! String
let testMode = info["TestMode"] as! String
let base = URL(fileURLWithPath: info["Fixture"] as! String)
let log = base.appendingPathComponent("events")

func record(_ event: String) {
    let history = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    try! (history + event + "\n").write(to: log, atomically: true, encoding: .utf8)
}

extension UpdateController {
    fileprivate func checkRetryAfterRollback() throws {
        let release = AppUpdate.Release(
            tagName: "v0.5.0", draft: false, prerelease: false,
            assets: [.init(name: AppUpdate.archive, size: 100), .init(name: AppUpdate.signature, size: 88)])
        var rechecks = 0
        waitReason = { recheck in
            if recheck { rechecks += 1 }
            return nil
        }
        nextCheck = Date().addingTimeInterval(86_000)
        try consider(release, manual: false)
        precondition(pending == nil && message == AppUpdate.Failure.launch.message)
        for choice in [UpdateMode.notify, .install] {
            mode = choice
            try consider(release, manual: true)
            precondition(buttonTitle == "0.5.0 다시 설치" && message == AppUpdate.Failure.launch.message)
            for _ in 0..<60 { tick() }
            precondition(!busy && rechecks == 0 && pending?.version == "0.5.0")
        }
        waitReason = { recheck in
            if recheck { rechecks += 1 }
            return "전원을 연결하세요"
        }
        action()
        precondition(!busy && rechecks == 1 && message.contains("전원"))
        // Rejected, interrupted or legacy attempts lack a verified rollback.
        AppUpdate.block(release.version)
        try consider(release, manual: true)
        precondition(pending == nil && message.contains("건너뜀"))
    }

    fileprivate func checkSchedule() {
        waitReason = { _ in nil }
        precondition(buttonTitle == "업데이트 확인")
        precondition(note == nil)
        message = Self.current
        precondition(note == Self.current)
        var transitions = 0
        changed = { transitions += 1 }
        busy = true
        busy = false
        precondition(transitions == 2)
        changed = nil
        message = AppUpdate.Failure.network.message
        precondition(note == message)
        showAvailable(.init(tagName: "v0.5.0", draft: false, prerelease: false, assets: []), reason: "전원을 연결하세요")
        precondition(note?.contains("전원") == true)
        pending = .init(tagName: "v0.5.0", draft: false, prerelease: false, assets: [])
        schedule(after: 86_400)
        let relaunched = UpdateController()
        relaunched.restoreSchedule()
        precondition(relaunched.message.isEmpty && relaunched.nextCheck < Date())
        mode = .notify
        precondition(buttonTitle == "0.5.0 설치" && message.hasPrefix("업데이트 0.5.0 있음"))
        mode = .install
        precondition(buttonTitle == "다시 확인" && !busy)
        var rechecks = 0
        waitReason = { recheck in
            if recheck { rechecks += 1 }
            return nil
        }
        retryInstallAfter = .now.advanced(by: .seconds(60))
        for _ in 0..<60 { tick() }
        precondition(!busy && message.contains("잠시 후") && rechecks == 0)
        waitReason = { _ in "전원을 연결하세요" }
        tick()
        precondition(!busy && message.hasPrefix("업데이트 0.5.0 있음") && message.contains("전원"))
        pending = nil
        defer {
            for key in ["updateCheckedVersion", "updateLanguage", "nextUpdateCheck", "updateResult"] {
                defaults.removeObject(forKey: key)
            }
        }
        message = "new app"
        schedule(after: 86_400, for: "0.5.0")
        precondition(defaults.string(forKey: "updateCheckedVersion") == "0.5.0")
        let rolledBack = UpdateController()
        rolledBack.restoreSchedule()
        precondition(rolledBack.message.isEmpty && rolledBack.nextCheck < Date())
        schedule(after: 86_400)
        let same = UpdateController()
        same.restoreSchedule()
        precondition(same.message == message && same.nextCheck > Date())
        same.waitReason = { _ in nil }
        same.mode = .notify
        same.mode = .install
        precondition(!same.busy && same.message == message)
        Language.korean = false
        let english = UpdateController()
        english.restoreSchedule()
        Language.korean = true
        precondition(english.message.isEmpty && english.nextCheck < Date())
        failed(AppUpdate.Failure.installed)
        precondition((3500...3600).contains(nextCheck.timeIntervalSinceNow) && note?.contains("태그") == true)
        defaults.removeObject(forKey: "updateCheckedVersion")
        let legacy = UpdateController()
        legacy.restoreSchedule()
        precondition(legacy.message.isEmpty && legacy.nextCheck < Date())
    }

    fileprivate func checkFailedRestore() {
        waitReason = { _ in nil }
        precondition(ready && canRunAdminTools)
        replacing = true
        precondition(!canRunAdminTools)
        replacing = false
        failed(AppUpdate.Failure.restore)
        let warning = note
        precondition(!ready && recoveryRequired && !canRunAdminTools)
        precondition(warning?.contains("다시 설치") == true)
        tick()
        action()
        mode = .notify
        mode = .install
        precondition(!busy && note == warning)
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            if appVersion == "0.5.0" {
                if testMode == "earlyCrash" {
                    try? await Task.sleep(for: .milliseconds(180))
                    exit(4)
                }
                guard let old = AppHandoff.predecessor() else { exit(3) }
                record("waiting")
                await AppHandoff.wait(for: old) {
                    record("active")
                    exit(0)
                }
                return
            }
            if testMode == "normal" { UpdateController().checkSchedule() }
            let installed = base.appendingPathComponent("installed/Test.app")
            let staged = base.appendingPathComponent(testMode == "missing" ? "missing/Test.app" : "candidate/Test.app")
            do {
                try await AppUpdate.replace(installed: installed, candidate: staged, version: "0.5.0") {
                    if testMode == "restore" {
                        try FileManager.default.moveItem(at: staged, to: base.appendingPathComponent("saved.app"))
                        throw AppUpdate.Failure.launch
                    }
                    try await AppHandoff.launch(installed, version: testMode == "wrong" ? "0.6.0" : "0.5.0")
                }
                record("retiring")
            } catch {
                if (error as? AppUpdate.Failure) == .restore {
                    UpdateController().checkFailedRestore()
                } else if (error as? AppUpdate.Failure) == .launch {
                    try! UpdateController().checkRetryAfterRollback()
                }
                precondition(UserDefaults.standard.string(forKey: "rolledBackUpdate") == nil)
                record("previous active \(error)")
            }
            let blocked = UserDefaults.standard.string(forKey: "blockedUpdate")
            if let blocked { record("skipped " + blocked) }
            AppUpdate.block(nil)
            NSApp.terminate(nil)
        }
    }
}

@main enum Check {
    @MainActor static func main() {
        guard Bundle.main.bundleIdentifier?.hasPrefix("io.github.jukqaz.lidward.handoff-test-") == true else { exit(1) }
        if appVersion == "0.5.0" {
            guard AppHandoff.predecessor() != nil, testMode != "noStart" else { exit(5) }
        }
        // The fixture bundle declares no languages; the checks read Korean.
        Language.korean = true
        let app = NSApplication.shared
        let delegate = Delegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        DispatchQueue.main.asyncAfter(deadline: .now() + 28) { exit(6) }
        withExtendedLifetime(delegate) { app.run() }
    }
}
