import Foundation

final class LogSharer {
    private let preferences: Preferences
    private let door: LogDoor?
    private var running = false
    private var again = false
    private var due = ContinuousClock.now

    init(_ preferences: Preferences, door: LogDoor? = LogDoor.address.map { LogDoor(url: $0) }) {
        (self.preferences, self.door) = (preferences, door)
        if preferences.crashesUntil == nil { preferences.crashesUntil = .now }
    }

    var available: Bool { door != nil }

    func tick() {
        guard door != nil, .now >= due else { return }
        run()
    }

    func turn(on: Bool) {
        if let id = preferences.shareID { preferences.forgetting += [id] }
        preferences.shareID = on ? Self.fresh() : nil
        preferences.sharedUntil = nil
        preferences.sharedAt = nil
        run()
    }

    static func preview() -> [Report]? { read(id: fresh(), since: .distantPast) }

    private static func fresh() -> String { UUID().uuidString.replacing("-", with: "").lowercased() }

    private static var macOS: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    private static func read(id: String, since: Date) -> [Report]? {
        let log = LidwardCLI.logs()
        guard log.ok else { return nil }
        return log.output.split(separator: "\n")
            .compactMap { Report($0, id: id, version: appVersion, macOS: macOS) }.filter { $0.date > since }
    }

    private func run() {
        guard let door else { return }
        guard !running else {
            again = true
            return
        }
        running = true
        due = .now + .seconds(3600)
        let preferences = preferences
        Task.detached(priority: .utility) {
            await Self.work(door, preferences)
            await MainActor.run {
                self.running = false
                guard self.again else { return }
                self.again = false
                self.run()
            }
        }
    }

    static func work(
        _ door: LogDoor, _ preferences: Preferences, crashes: (Date) -> [String] = CrashReports.read,
        logs: (String, Date) -> [Report]? = read
    ) async {
        for id in preferences.forgetting {
            guard await door.forget(id) != .later else { return }
            await MainActor.run { preferences.forgetting.removeAll { $0 == id } }
        }
        let since = preferences.crashesUntil ?? .now
        let found = crashes(since).compactMap { Report($0, id: nil, version: appVersion, macOS: macOS) }
            .filter { $0.date > since }.sorted { $0.date < $1.date }
        for batch in Report.batches(found) {
            guard await door.send(batch) != .later else { return }
            preferences.crashesUntil = batch.last?.date
        }
        guard let id = preferences.shareID, preferences.sharedAt?.timeIntervalSinceNow ?? -.infinity < -86_400,
            let found = logs(id, preferences.sharedUntil ?? .distantPast)
        else { return }
        for batch in Report.batches(found) {
            guard preferences.shareID == id, await door.send(batch) != .later else { return }
            if preferences.shareID == id { preferences.sharedUntil = batch.last?.date }
        }
        if preferences.shareID == id { preferences.sharedAt = .now }
    }
}
