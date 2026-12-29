import Foundation
import ServiceManagement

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

enum LidwardCLI {
    static let path = "/usr/local/bin/lidward"

    static var switchedOff: Bool {
        let job = URL(filePath: "/Library/LaunchDaemons/io.github.jukqaz.lidward.plist")
        return SMAppService.statusForLegacyPlist(at: job) == .requiresApproval
    }

    static var bundled: String? { Bundle.main.url(forAuxiliaryExecutable: "lidward-cli")?.path }

    struct Result {
        var ok: Bool
        var output: String
        var cancelled = false
    }

    static let logDays = 7

    static func logs(latest: Int? = nil) -> Result {
        exec(newest, ["logs", "--since", "\(logDays)d", "--json"] + (latest.map { ["-n", String($0)] } ?? []))
    }

    static func status() -> Result { exec(newest, ["status", "--json"], timeout: 10) }

    static func adapterWatts() -> Int? {
        exec("/usr/bin/pmset", ["-g", "ac"], timeout: 5).output.firstMatch(of: #/Wattage = (\d+)W/#).flatMap {
            Int($0.1)
        }
    }

    static func sleepSettings() -> String {
        exec("/usr/bin/pmset", ["-g", "custom"], timeout: 5).output.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static let control = URL(filePath: "/Library/Application Support/lidward/control")
    private static let quitNote = control.appending(path: "quit")

    static var stopped: Bool { FileManager.default.fileExists(atPath: quitNote.path(percentEncoded: false)) }

    static func stopService() -> Result {
        do { try Data().write(to: quitNote) } catch { return Result(ok: false, output: error.localizedDescription) }
        return Result(ok: true, output: "")
    }

    static func startService() -> Bool { (try? FileManager.default.removeItem(at: quitNote)) != nil }

    static func register(_ path: String = Bundle.main.bundlePath) {
        let note = control.appending(path: "app")
        guard let place = place(path), (try? Data(contentsOf: note)) != Data(place.utf8) else { return }
        try? Data(place.utf8).write(to: note, options: .atomic)
    }

    static func place(_ path: String) -> String? {
        let number = (try? FileManager.default.attributesOfItem(atPath: path))?[.systemFileNumber] as? UInt64
        return number.map { "\(path)\n\($0)" }
    }

    static func others() -> Result { exec(newest, ["others", "--json"], timeout: 10) }

    static func set(_ arguments: [String], older: Bool = false) -> Result {
        exec(older ? path : newest, ["set"] + arguments, timeout: 10)
    }

    static var newest: String { bundled ?? path }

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
                tr("Lidward needs to install what keeps your Mac awake.", "Lidward가 절전 방지에 필요한 구성 요소를 설치합니다."),
            ], timeout: nil)
        r.cancelled = r.output.contains("(-128)")
        return r
    }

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
