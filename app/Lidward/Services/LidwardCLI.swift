import Foundation

/// The app, bundled CLI and service use the same three-part release numbers.
/// Ambiguous or incomplete versions must never trigger an installation.
enum LidwardVersion {
    static func isOlder(_ current: String, than next: String) -> Bool? {
        guard let here = parts(current), let there = parts(next) else { return nil }
        return here.lexicographicallyPrecedes(there)
    }

    private static func parts(_ version: String) -> [Int]? {
        let segments = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = segments.compactMap { Int($0) }
        guard segments.count == 3, numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
            numbers.map(String.init).joined(separator: ".") == version
        else { return nil }
        return numbers
    }
}

/// Blocking service and log operations run on the app’s serial queue.
enum LidwardCLI {
    static let path = "/usr/local/bin/lidward"

    /// The CLI shipped inside the app (Contents/MacOS/lidward-cli; not
    /// "lidward", which would collide with "Lidward" on a case-insensitive
    /// volume). Used to install or update the daemon.
    static var bundled: String? { Bundle.main.url(forAuxiliaryExecutable: "lidward-cli")?.path }

    struct Result {
        var ok: Bool
        var output: String
        /// The user pressed Cancel in the macOS password dialog.
        var cancelled = false
    }

    /// How far back the settings and an exported log go.
    static let logDays = 7

    /// About a thousand lines.
    static func logs() -> Result {
        exec(newest, ["logs", "--since", "\(logDays)d", "-n", "20000", "--json"])
    }

    /// What the service reports right now, as JSON.
    static func status() -> Result { exec(newest, ["status", "--json"], timeout: 10) }

    /// What the charger, or a display that charges the Mac, can deliver.
    static func adapterWatts() -> Int? {
        // The rest of the answer has a serial number.
        exec("/usr/bin/pmset", ["-g", "ac"], timeout: 5).output.firstMatch(of: #/Wattage = (\d+)W/#).flatMap {
            Int($0.1)
        }
    }

    /// When macOS itself sleeps, on battery and on power, in one line.
    static func sleepSettings() -> String {
        exec("/usr/bin/pmset", ["-g", "custom"], timeout: 5).output.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Tells the service where the app is. Once it is gone, the service removes
    /// itself. Only an administrator may write there.
    static func register(_ path: String = Bundle.main.bundlePath) {
        let note = URL(filePath: "/Library/Application Support/lidward/control/app")
        guard let place = place(path), (try? Data(contentsOf: note)) != Data(place.utf8) else { return }
        try? Data(place.utf8).write(to: note, options: .atomic)
    }

    /// The path and the folder's file number, which finds the app after it was
    /// moved or renamed. A running app keeps its old path, so then there is nothing to tell.
    static func place(_ path: String) -> String? {
        let number = (try? FileManager.default.attributesOfItem(atPath: path))?[.systemFileNumber] as? UInt64
        return number.map { "\(path)\n\($0)" }
    }

    /// Other apps that prevent sleep, as a JSON list of paths.
    static func others() -> Result { exec(newest, ["others", "--json"], timeout: 10) }

    /// Writes the user's choice. Administrators need no password for it. An
    /// older service refuses what a newer command writes.
    static func set(_ arguments: [String], older: Bool = false) -> Result {
        exec(older ? path : newest, ["set"] + arguments, timeout: 10)
    }

    static var newest: String { bundled ?? path }

    /// macOS shows its own admin password dialog; the app never sees the password.
    static func install() -> Result {
        guard let cli = bundled else { return Result(ok: false, output: "lidward-cli is missing from the app") }
        let path = "'" + cli.replacingOccurrences(of: "'", with: "'\\''") + "'"
        var r = exec(
            "/usr/bin/osascript",
            [
                "-e", "on run argv",
                "-e", "do shell script (item 1 of argv) with administrator privileges with prompt (item 2 of argv)",
                "-e", "end run",
                "\(path) install 2>&1",
                tr("Lidward가 절전 방지에 필요한 구성 요소를 설치합니다.", "Lidward needs to install what keeps your Mac awake."),
            ], timeout: nil)
        r.cancelled = r.output.contains("(-128)")
        return r
    }

    /// Runs any tool and collects stdout and stderr together. A tool still
    /// running after `timeout` is stopped, so a stuck CLI can't hold the
    /// serial queue (and every control) forever. `nil` waits for good: the
    /// install waits on the macOS password dialog.
    static func exec(_ tool: String, _ args: [String], timeout: TimeInterval? = 30) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        let done = DispatchGroup()
        done.enter()
        p.terminationHandler = { _ in done.leave() }
        do {
            try p.run()
        } catch {
            return Result(ok: false, output: "couldn’t start: \(error.localizedDescription)")
        }
        // Bound both waits. A descendant can keep the pipe open after the
        // CLI exits, and a non-cooperative CLI can ignore SIGTERM.
        let input = out.fileHandleForReading
        let reader = DispatchSource.makeReadSource(fileDescriptor: input.fileDescriptor)
        var data = Data()
        done.enter()
        reader.setEventHandler {
            let chunk = input.availableData
            if chunk.isEmpty { reader.cancel() } else { data.append(chunk) }
        }
        reader.setCancelHandler {
            try? input.close()
            done.leave()
        }
        reader.resume()
        defer { reader.cancel() }
        let deadline = timeout.map { DispatchTime.now() + $0 } ?? .distantFuture
        if done.wait(timeout: deadline) == .timedOut, let t = timeout {
            if p.isRunning {
                p.terminate()
                if done.wait(timeout: .now() + 0.25) == .timedOut && p.isRunning {
                    kill(p.processIdentifier, SIGKILL)
                }
            }
            return Result(ok: false, output: "no answer within \(t) s")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return Result(ok: false, output: String(decoding: data, as: UTF8.self))
        }
        return Result(
            ok: p.terminationReason == .exit && p.terminationStatus == 0,
            output: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
