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
            precondition(buttonTitle == "Reinstall 0.5.0" && message == AppUpdate.Failure.launch.message)
            for _ in 0..<60 { tick() }
            precondition(!busy && rechecks == 0 && pending?.version == "0.5.0")
        }
        waitReason = { recheck in
            if recheck { rechecks += 1 }
            return "Connect power"
        }
        action()
        precondition(!busy && rechecks == 1 && message.contains("power"))
        AppUpdate.block(release.version)
        try consider(release, manual: true)
        precondition(pending == nil && message.contains("Skipping"))
    }

    fileprivate func checkSchedule() {
        waitReason = { _ in nil }
        precondition(buttonTitle == "Check for Updates")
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
        showAvailable(.init(tagName: "v0.5.0", draft: false, prerelease: false, assets: []), reason: "Connect power")
        precondition(note?.contains("power") == true)
        pending = .init(tagName: "v0.5.0", draft: false, prerelease: false, assets: [])
        schedule(after: 86_400)
        let relaunched = UpdateController()
        relaunched.restoreSchedule()
        precondition(relaunched.message.isEmpty && relaunched.nextCheck < Date())
        mode = .notify
        precondition(buttonTitle == "Install 0.5.0" && message.hasPrefix("Update 0.5.0 available"))
        mode = .install
        precondition(buttonTitle == "Check Again" && !busy)
        var rechecks = 0
        waitReason = { recheck in
            if recheck { rechecks += 1 }
            return nil
        }
        retryInstallAfter = .now.advanced(by: .seconds(60))
        for _ in 0..<60 { tick() }
        precondition(!busy && message == "Update 0.5.0 available. Trying again shortly" && rechecks == 0)
        waitReason = { _ in "Connect power" }
        tick()
        precondition(!busy && message == "Update 0.5.0 available. Connect power")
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
        Language.korean = true
        let translated = UpdateController()
        translated.restoreSchedule()
        Language.korean = false
        precondition(translated.message.isEmpty && translated.nextCheck < Date())
        failed(AppUpdate.Failure.installed)
        precondition((3500...3600).contains(nextCheck.timeIntervalSinceNow) && note?.contains("tag") == true)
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
        precondition(warning == AppUpdate.Failure.restore.message)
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
        if testMode == "together" {
            let app = NSApplication.shared
            if AppHandoff.anotherCameFirst() { exit(0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { exit(0) }
            app.run()
        }
        if appVersion == "0.5.0" {
            guard AppHandoff.predecessor() != nil, testMode != "noStart" else { exit(5) }
        }
        Language.korean = false
        let app = NSApplication.shared
        let delegate = Delegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        DispatchQueue.main.asyncAfter(deadline: .now() + 28) { exit(6) }
        withExtendedLifetime(delegate) { app.run() }
    }
}
