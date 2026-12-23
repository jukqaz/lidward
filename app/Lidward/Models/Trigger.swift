import Foundation

/// Something that turns it on by itself. Every condition chosen in it has to
/// be met. The service checks external power on its own; the app checks these.
struct Trigger: Codable, Equatable, Identifiable {
    struct Hours: Codable, Equatable {
        /// 1 is Sunday, as in `Calendar`.
        var days = [2, 3, 4, 5, 6]
        /// Minutes after midnight. An end before the start is on the next day.
        var from = 9 * 60
        var to = 18 * 60

        var valid: Bool {
            !days.isEmpty && Set(days).count == days.count && days.allSatisfy((1...7).contains)
                && [from, to].allSatisfy((0..<1440).contains)
        }
    }

    var id = UUID().uuidString
    var name = ""
    var on = false
    var power = false
    var display = false
    /// Bundle identifiers; one of them is enough.
    var apps: [String] = []
    var inFront = false
    var hours: Hours?

    static let most = 8
    static let mostApps = 6
    static let longestName = 20

    enum Condition: CaseIterable {
        case power, display, apps, hours

        var title: String {
            switch self {
            case .power: tr("전원 연결", "Plugged in")
            case .display: tr("외장 화면", "External display")
            case .apps: tr("앱", "App")
            case .hours: tr("시간대", "Time of day")
            }
        }
        var symbol: String {
            switch self {
            case .power: "powerplug"
            case .display: "display"
            case .apps: "macwindow"
            case .hours: "clock"
            }
        }
    }

    var conditions: [Condition] {
        Condition.allCases.filter {
            switch $0 {
            case .power: power
            case .display: display
            case .apps: !apps.isEmpty
            case .hours: hours != nil
            }
        }
    }

    /// The same trigger with the same conditions, whatever its name.
    func meets(as other: Trigger) -> Bool {
        var copy = self
        (copy.name, copy.on) = (other.name, other.on)
        return copy == other
    }

    /// Without a condition it never does anything.
    var active: Bool { on && !conditions.isEmpty }

    // MARK: Presets

    /// Off until the user wants them.
    static let presets = [
        Trigger(id: "display", display: true),
        Trigger(
            id: "meeting", apps: ["us.zoom.xos", "com.microsoft.teams2", "Cisco-Systems.Spark", "com.apple.FaceTime"]),
        Trigger(
            id: "slides", apps: ["com.apple.Keynote", "com.apple.iWork.Keynote", "com.microsoft.Powerpoint"],
            inFront: true),
        Trigger(id: "work", power: true, hours: Hours()),
    ]

    private var preset: (title: String, symbol: String)? {
        switch id {
        case "display": (tr("외장 화면", "External display"), "display")
        case "meeting": (tr("화상 회의", "Video calls"), "video")
        case "slides": (tr("발표", "Presenting"), "play.rectangle")
        case "work": (tr("근무 시간", "Working hours"), "briefcase")
        default: nil
        }
    }

    /// What presets call an app that isn't installed.
    static let known = [
        "us.zoom.xos": "Zoom", "com.microsoft.teams2": "Microsoft Teams", "Cisco-Systems.Spark": "Webex",
        "com.apple.FaceTime": "FaceTime", "com.apple.Keynote": "Keynote", "com.apple.iWork.Keynote": "Keynote",
        "com.microsoft.Powerpoint": "PowerPoint",
    ]

    var title: String {
        if !name.isEmpty { return name }
        if let preset { return preset.title }
        let parts = conditions.map(\.title)
        return parts.isEmpty ? tr("새 트리거", "New trigger") : parts.joined(separator: " + ")
    }

    var symbol: String { preset?.symbol ?? conditions.last?.symbol ?? "bolt" }
}

/// What the app can see right now.
struct Surroundings: Equatable {
    var plugged = false
    var externalDisplay = false
    var running: Set<String> = []
    var inFront: String?
    /// 1 is Sunday.
    var weekday = 1
    var minute = 0

    func meet(_ t: Trigger) -> Bool {
        t.active
            && t.conditions.allSatisfy {
                switch $0 {
                case .power: plugged
                case .display: externalDisplay
                case .apps: t.inFront ? inFront.map(t.apps.contains) ?? false : t.apps.contains(where: running.contains)
                case .hours: t.hours.map(within) ?? false
                }
            }
    }

    private func within(_ h: Trigger.Hours) -> Bool {
        if h.from == h.to { return h.days.contains(weekday) }
        if h.from < h.to { return h.days.contains(weekday) && (h.from..<h.to).contains(minute) }
        // The hours after midnight belong to the day before.
        let yesterday = weekday == 1 ? 7 : weekday - 1
        return minute >= h.from && h.days.contains(weekday) || minute < h.to && h.days.contains(yesterday)
    }
}

/// When to tell the service that one of the app’s triggers is met. It forgets
/// the answer after two minutes, so a closed app can’t keep the Mac awake.
struct Lease {
    static let seconds = 120
    static let met = ["--met", "\(seconds)"]
    static let over = ["--met", "0"]
    private var sent: (met: Bool, at: ContinuousClock.Instant)?
    private var retryAt: ContinuousClock.Instant?

    /// The arguments to send, or nil if the service knows enough. An answer
    /// that someone else gave is left to run out: ending it could put a Mac
    /// to sleep that another user keeps awake.
    mutating func next(met: Bool, known: Bool, now: ContinuousClock.Instant = .now) -> [String]? {
        if let retryAt, now < retryAt { return nil }
        guard sent != nil || met else { return nil }
        if let sent, sent.met == met {
            // A report that changes nothing within seconds was not accepted.
            let age = sent.at.duration(to: now)
            guard met == known ? met && age >= .seconds(60) : age >= .seconds(10) else { return nil }
        }
        (sent, retryAt) = ((met, now), nil)
        return met ? Self.met : Self.over
    }

    /// The service didn’t get the last one. There is time for several more
    /// tries before the answer runs out.
    mutating func failed(now: ContinuousClock.Instant = .now) {
        sent?.at = now.advanced(by: .seconds(-60))
        retryAt = now.advanced(by: .seconds(10))
    }

    mutating func end() { (sent, retryAt) = (nil, nil) }
}
