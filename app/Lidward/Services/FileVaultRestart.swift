import AppKit

enum FileVaultRestart {
    /// Checks the Mac, asks for the password and restarts. Every way out
    /// without a restart says why, except cancelling.
    @MainActor static func begin() async {
        let apple = tr("Apple 메뉴에서 재시동하세요.", "Use Restart in the Apple menu.")
        let state = await Task.detached { FileVault.read() }.value
        guard ScreenController.sessionOnConsole() else { return }
        AppLog.note("restart", "FileVault: \(state)")
        switch state {
        case .off: Dialogs.tell(tr("FileVault가 꺼져 있습니다", "FileVault is off"), apple)
        case .unsupported: Dialogs.tell(tr("지원하지 않는 Mac입니다", "This Mac doesn’t support it"), apple)
        case .unavailable: Dialogs.stillChecking()
        case .supported:
            var accepted = false
            do {
                guard let process = try request() else { return }
                accepted = await Task.detached { run(process) }.value
            } catch {}
            AppLog.note("restart", accepted ? "accepted" : "refused", accepted ? .info : .error)
            if !accepted && ScreenController.sessionOnConsole() {
                Dialogs.tell(
                    tr("재시동하지 못했습니다", "Couldn’t restart"),
                    tr("로그인 암호와 관리자 권한을 확인하세요.", "Check the password and your administrator rights."))
            }
        }
    }

    static let title = { tr("FileVault 재시동", "Restart with FileVault") }
    static let effect = { tr("이번 한 번만 디스크 암호를 건너뜁니다.", "Skips the disk password, just this once.") }

    static func prompt() -> (NSAlert, NSSecureTextField) {
        let alert = Dialogs.make(
            title(),
            effect() + "\n" + tr("작업을 먼저 저장하세요.", "Save your work first."))
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 228, height: 22))
        field.placeholderString = tr("Mac 로그인 암호", "Mac login password")
        alert.accessoryView = field
        let restart = alert.addButton(withTitle: tr("재시동", "Restart"))
        let cancel = alert.addButton(withTitle: Words.cancel)
        alert.layout()
        restart.keyEquivalent = ""
        restart.isEnabled = false
        restart.hasDestructiveAction = true
        cancel.keyEquivalent = "\u{1b}"
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        alert.window.initialFirstResponder = field
        return (alert, field)
    }

    static func request() throws -> Process? {
        guard ScreenController.sessionOnConsole() else { return nil }
        let (alert, field) = prompt()
        let edit = NotificationCenter.default.addObserver(
            forName: NSControl.textDidChangeNotification, object: field, queue: .main
        ) { _ in
            alert.buttons[0].isEnabled = !field.stringValue.isEmpty
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(120))
        let timeout = Timer(timeInterval: 0.5, repeats: true) { _ in
            if NSApp.modalWindow === alert.window
                && (ContinuousClock.now >= deadline || !ScreenController.sessionOnConsole())
            {
                NSApp.abortModal()
            }
        }
        RunLoop.main.add(timeout, forMode: .modalPanel)
        defer {
            timeout.invalidate()
            NotificationCenter.default.removeObserver(edit)
            field.currentEditor()?.string = ""
            field.stringValue = ""
        }
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn, ContinuousClock.now < deadline,
            ScreenController.sessionOnConsole()
        else { return nil }
        return try prepare(user: NSUserName(), password: field.stringValue)
    }

    // Preload two independent, bounded inputs. A rejected sudo password must
    // encounter EOF, never a second attempt made from the FileVault plist.
    private static func input(_ data: inout Data) throws -> FileHandle {
        defer { data.resetBytes(in: data.indices) }
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        let writer = pipe.fileHandleForWriting
        guard fcntl(reader.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0,
            fcntl(writer.fileDescriptor, F_SETFL, O_NONBLOCK) == 0
        else { throw CocoaError(.fileWriteUnknown) }
        try writer.write(contentsOf: data)
        try writer.close()
        return reader
    }

    static func prepare(user: String, password: String) throws -> Process {
        guard !user.isEmpty, !password.isEmpty, password.utf8.count < 1024,
            !password.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 })
        else { throw CocoaError(.coderInvalidValue) }

        // fd 0 is only for sudo. Its child switches to the separate read end
        // on fd 1, then discards output. Only a numeric UID enters the script.
        let command = """
            [ "$(/usr/bin/stat -f %u /dev/console)" = "\(getuid())" ] || exit 1
            [ "$(/usr/bin/fdesetup isactive)" = true ] || exit 1
            exec /usr/bin/fdesetup authrestart -inputplist -delayminutes 0 <&1 >/dev/null
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.arguments = ["-k", "-S", "-p", "", "--", "/bin/sh", "-c", command]
        process.standardError = FileHandle.nullDevice
        var line = Data(password.utf8)
        line.append(10)
        process.standardInput = try input(&line)
        var plist = try PropertyListSerialization.data(
            fromPropertyList: ["Username": user, "Password": password], format: .xml, options: 0)
        process.standardOutput = try input(&plist)
        return process
    }

    static func run(_ process: Process) -> Bool {
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        let started = (try? process.run()) != nil
        try? (process.standardInput as? FileHandle)?.close()
        try? (process.standardOutput as? FileHandle)?.close()
        guard started else { return false }
        if done.wait(timeout: .now() + 60) == .timedOut {
            if process.isRunning { process.terminate() }
            return false
        }
        return process.terminationReason == .exit && process.terminationStatus == 0
    }
}
