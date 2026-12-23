import Foundation
import System

/// What the app did and saw, as JSON lines like the service's, so that
/// `lidward logs` shows both in one order. The file stays on this Mac, and no
/// line names a network, a person or a folder of theirs.
enum AppLog {
    enum Level: String {
        case info = "INFO"
        case warn = "WARN"
        case error = "ERROR"
    }

    /// Set by the running app only, so that tests leave no traces.
    static var folder: URL?
    /// Past this size the file becomes `app.1.jsonl`, in place of the one before.
    static var limit = 1024 * 1024
    private static let queue = DispatchQueue(label: "io.github.jukqaz.lidward.log")
    private static let clock = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        format.timeZone = .autoupdatingCurrent
        return format
    }()
    private static var trouble: (text: String, at: ContinuousClock.Instant)?

    static func note(_ event: String, _ message: String, _ level: Level = .info, _ fields: [String: Any] = [:]) {
        queue.sync {
            guard let folder else { return }
            let text = String(message.replacingOccurrences(of: NSHomeDirectory(), with: "~").prefix(500))
            if level != .info {
                // Trouble that repeats every few seconds must not push out the rest.
                if let trouble, trouble.text == event + text, trouble.at.duration(to: .now) < .seconds(600) { return }
                trouble = (event + text, .now)
            }
            let line = fields.merging([
                "timestamp": clock.string(from: Date()), "level": level.rawValue, "by": "app", "event": event,
                "message": text,
            ]) { $1 }
            guard let data = try? JSONSerialization.data(withJSONObject: line, options: .sortedKeys) else { return }
            write(data + [10], in: folder)
        }
    }

    private static func write(_ line: Data, in folder: URL) {
        let files = FileManager.default
        let (current, last) = (folder.appending(path: "app.jsonl"), folder.appending(path: "app.1.jsonl"))
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        guard
            let file = try? FileDescriptor.open(
                FilePath(current.path), .writeOnly, options: [.append, .create, .noFollow], permissions: .ownerReadWrite
            )
        else { return }
        let size = try? file.closeAfter {
            try file.writeAll(line)
            return try file.seek(offset: 0, from: .end)
        }
        if let size, size > limit {
            try? files.removeItem(at: last)
            try? files.moveItem(at: current, to: last)
        }
    }
}
