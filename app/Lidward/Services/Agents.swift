import Foundation

/// Finds a coding agent at work. Agents rarely ask macOS to stay awake, so
/// this looks at when their session logs last changed, never at what they
/// say, and at commands they are running. The service trusts a report for 30 s.
enum Agents {
    static let report = "/Library/Application Support/lidward/control/working.json"
    static let interval: Duration = .seconds(10)
    /// Long thinking keeps a log silent. Longer gaps are rare while working.
    static let silence: TimeInterval = 300
    private static let logs = [("Claude Code", ".claude/projects"), ("Codex", ".codex/sessions")]

    struct Tool: Equatable {
        let pid: Int
        let parent: Int
        /// Seconds since it started.
        let age: Int
        let command: String
    }

    static func working(home: URL = FileManager.default.homeDirectoryForCurrentUser, tools: () -> [Tool] = running)
        -> String?
    {
        let since = Date().addingTimeInterval(-silence)
        return logs.first { changed(in: home.appendingPathComponent($0.1), since: since) }?.0 ?? busy(tools())
    }

    private static func changed(in folder: URL, since: Date) -> Bool {
        let key = URLResourceKey.contentModificationDateKey
        // People keep these folders elsewhere and link to them.
        let files = FileManager.default.enumerator(
            at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: [key])
        while let file = files?.nextObject() as? URL {
            guard file.pathExtension == "jsonl",
                let date = try? file.resourceValues(forKeys: [key]).contentModificationDate
            else { continue }
            if date >= since { return true }
        }
        return false
    }

    /// A long command writes nothing to the log, but its shell is a child of
    /// the agent. After an hour it is more likely a server left running.
    static func busy(_ tools: [Tool]) -> String? {
        let agents = Dictionary(tools.map { ($0.pid, $0.agent) }, uniquingKeysWith: { first, _ in first })
        for tool in tools where shells.contains(tool.name) && tool.age < 3600 {
            guard let name = agents[tool.parent] ?? nil else { continue }
            // Claude Code keeps shells for itself, too. Only commands load the
            // snapshot of the user's shell.
            if name != "Claude Code" || tool.command.contains("/shell-snapshots/") { return name }
        }
        return nil
    }

    private static let shells: Set = ["sh", "bash", "zsh", "fish", "dash"]

    private static func running() -> [Tool] {
        let list = LidwardCLI.exec(
            "/bin/ps", ["-axo", "pid=,ppid=,etime=,command="], timeout: 5, environment: ["LC_ALL": "C"])
        return list.ok ? list.output.split(separator: "\n").compactMap { Tool(line: $0) } : []
    }

    /// Tell the service. Without administrator rights this fails, and the
    /// service still sees tools that ask macOS to stay awake.
    static func tell(_ name: String, at path: String = report) {
        let body: [String: Any] = ["name": name, "at": Int(Date().timeIntervalSince1970)]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

extension Agents.Tool {
    /// One line of `ps`: pid, parent, [[days-]hours:]minutes:seconds, command.
    init?(line: Substring) {
        let parts = line.split(separator: " ", maxSplits: 3)
        guard parts.count == 4, let pid = Int(parts[0]), let parent = Int(parts[1]) else { return nil }
        let units = parts[2].split { $0 == "-" || $0 == ":" }.reversed().map { Int($0) }
        guard (2...4).contains(units.count), !units.contains(nil) else { return nil }
        let age = zip(units, [1, 60, 3600, 86400]).reduce(0) { $0 + ($1.0 ?? 0) * $1.1 }
        self.init(pid: pid, parent: parent, age: age, command: String(parts[3]))
    }

    private var path: Substring { command.prefix { $0 != " " } }
    /// A login shell shows up as “-zsh”.
    var name: String { String(path.split(separator: "/").last ?? "").trimmingPrefix("-").description }

    /// The same names as in the service.
    var agent: String? {
        if name == "claude" || path.contains("/share/claude/versions/") { return "Claude Code" }
        return name == "codex" || name.hasPrefix("codex-") ? "Codex" : nil
    }
}
