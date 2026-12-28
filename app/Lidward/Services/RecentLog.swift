import Foundation

final class RecentLog {
    static let files = [
        URL(filePath: "/var/log/lidward/lidward.jsonl"),
        URL.libraryDirectory.appending(path: "Logs/Lidward/app.jsonl"),
    ]

    private let files: [URL]
    private let load: () -> LidwardCLI.Result
    private var last: (changes: [Date?], at: ContinuousClock.Instant, result: LogEvent.ReadResult)?

    init(files: [URL] = files, load: @escaping () -> LidwardCLI.Result = { LidwardCLI.logs(latest: 20_000) }) {
        (self.files, self.load) = (files, load)
    }

    func read(now: ContinuousClock.Instant = .now) -> LogEvent.ReadResult {
        let changes = files.map {
            (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date
        }
        if let last, last.changes == changes, last.at.duration(to: now) < .seconds(60) { return last.result }
        let log = load()
        let result = LogEvent.read(log.output, commandOK: log.ok)
        last = log.ok ? (changes, now, result) : nil
        return result
    }
}
