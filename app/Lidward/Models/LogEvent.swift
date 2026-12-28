import Foundation

/// What the log of the last days adds up to.
struct Usage: Equatable {
    /// Seconds it stayed awake with the lid closed, and on battery.
    var closed = 0.0
    var battery = 0.0
    var pauses: [SafetyStop: Int] = [:]

    /// The state an event left behind, and since when.
    fileprivate struct Moment {
        var date: Date
        let on, closed, battery: Bool
    }
    /// The service writes one every 15 minutes. What it didn't write for longer
    /// than this doesn't count.
    private static let gap = 20 * 60.0

    fileprivate mutating func add(_ moment: Moment?, until date: Date, slept: Double = 0) {
        guard let moment, moment.on else { return }
        let seconds = max(0, min(date.timeIntervalSince(moment.date), Self.gap) - slept)
        if moment.closed { closed += seconds }
        if moment.battery { battery += seconds }
    }
}

/// The few changes a person cares about. Raw diagnostics stay in the log.
struct LogEvent: Equatable {
    enum Kind: Equatable {
        case on, off, slept, woke, updated, trouble
        case paused(SafetyStop)
        case lid(closed: Bool)
        case power(connected: Bool)
        case display
    }

    let date: Date
    let kind: Kind
    let title: String

    struct ReadResult: Equatable {
        let events: [LogEvent]
        let complete: Bool
        var usage = Usage()
    }

    static let limit = 100

    static func read(_ output: String, commandOK: Bool = true, now: Date = Date()) -> ReadResult {
        var complete = commandOK
        // ISO8601DateFormatter takes 50 times as long.
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var entries: [(date: Date, name: String, fields: [String: Any])] = []
        for line in output.split(separator: "\n") {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                let ts = o["timestamp"] as? String, let name = o["event"] as? String, !name.isEmpty
            else {
                complete = false
                continue
            }
            // The app notes what it did for the service's events. Only the
            // displays are its own to count.
            guard o["by"] == nil || o["external"] != nil else { continue }
            guard let date = try? iso.parse(ts) else {
                complete = false
                continue
            }
            entries.append((date, name, o))
        }
        var events: [LogEvent] = []
        var awake: Bool?
        var stop: LogEvent?
        var version: String?
        var usage = Usage()
        var moment: Usage.Moment?
        var around = Around()
        var asleep = 0.0
        for entry in entries.enumerated().sorted(by: { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }) {
            let (date, name, fields) = entry.element
            // Before what it leads to.
            events += around.changes(fields).map { LogEvent(date: date, kind: $0.0, title: $0.1) }
            if fields["by"] != nil { continue }
            let slept = (fields["slept_s"] as? Double) ?? 0
            usage.add(moment, until: date, slept: slept)
            moment?.date = date
            if name == "stop" {
                moment = nil
            } else if let phase = fields["phase"] as? String {
                moment = .init(
                    date: date, on: phase == "holding", closed: fields["lid"] as? String == "closed",
                    battery: fields["power"] as? String == "battery")
            }
            if name == "start" {
                // A restart alone changes nothing the user can see.
                let next = fields["version"] as? String
                if let next, let version, next != version, LidwardVersion.isOlder(version, than: next) != nil {
                    events.append(
                        LogEvent(date: date, kind: .updated, title: tr("\(next) 버전으로 업데이트", "Updated to \(next)")))
                }
                version = next ?? version
                continue
            }
            guard let (kind, title) = describe(name, fields) else { continue }
            var event = LogEvent(date: date, kind: kind, title: title)
            switch kind {
            case .paused:
                // The service notes a safety stop in every mode. It matters
                // only if a hold ends with it.
                stop = event
                continue
            case .on, .off:
                // Each service start announces its hold again.
                guard awake != (kind == .on) else { continue }
                awake = kind == .on
                if kind == .off, let stop, date.timeIntervalSince(stop.date) < 60 {
                    event = stop
                    if case .paused(let reason) = stop.kind { usage.pauses[reason, default: 0] += 1 }
                }
                stop = nil
            case .woke:
                // A sleeping Mac wakes by itself for moments. That is one sleep.
                let again = events.last.map { $0.kind == .woke && date.timeIntervalSince($0.date) - slept < 600 }
                if again == true { events.removeLast() } else { asleep = 0 }
                asleep += slept
                if asleep >= 60 {
                    let time = DaemonStatus.duration(Int(asleep / 60))
                    event = LogEvent(
                        date: date, kind: kind, title: tr("\(title) (\(time) 절전)", "\(title) (asleep \(time))"))
                }
            default: break
            }
            if let last = events.last, last.title == event.title, date.timeIntervalSince(last.date) < 600 { continue }
            events.append(event)
        }
        usage.add(moment, until: now)
        return ReadResult(events: events.suffix(limit).reversed(), complete: complete, usage: usage)
    }

    /// How the lid is and what is connected, as the last line said.
    private struct Around {
        var closed: Bool?
        var plugged: Bool?
        var displays: Int?

        mutating func changes(_ fields: [String: Any]) -> [(Kind, String)] {
            var changes: [(Kind, String)] = []
            let lid = ["closed": true, "open": false][fields["lid"] as? String]
            if let now = lid, let before = closed.replaced(by: now), now != before {
                changes.append((.lid(closed: now), now ? tr("덮개 닫힘", "Lid closed") : tr("덮개 열림", "Lid opened")))
            }
            let power = ["AC": true, "battery": false][fields["power"] as? String]
            if let now = power, let before = plugged.replaced(by: now), now != before {
                changes.append((.power(connected: now), now ? tr("전원 연결됨", "Plugged in") : tr("전원 끊김", "Unplugged")))
            }
            if let now = fields["external"] as? Int, let before = displays.replaced(by: now), now != before {
                changes.append(
                    (
                        .display,
                        now > before
                            ? tr("외장 화면 연결됨", "External display connected")
                            : tr("외장 화면 끊김", "External display disconnected")
                    ))
            }
            return changes
        }
    }

    private static func describe(_ event: String, _ o: [String: Any]) -> (Kind, String)? {
        let message = o["message"] as? String ?? ""
        switch event {
        case "holding": return (.on, tr("켜짐", "Turned on"))
        case "released": return (.off, tr("꺼짐", "Turned off"))
        case "sleep": return (.slept, tr("절전 요청", "Asked to sleep"))
        case "system_sleep": return (.woke, tr("깨어남", "Woke up"))
        case "thermal":
            return message.hasPrefix("thermal stop cleared") ? nil : (.paused(.heat), SafetyStop.heat.title)
        case "battery_low":
            return message.hasPrefix("battery is safe") ? nil : (.paused(.battery), SafetyStop.battery.title)
        case "closed_limit": return (.paused(.time), SafetyStop.time.title)
        case "conflict": return (.trouble, tr("다른 앱이 꺼서 다시 켜짐", "Turned on again after another app"))
        case "display_lost": return (.trouble, DaemonStatus.screenMayTurnOff)
        case "settings_invalid": return (.trouble, DaemonStatus.settingsUnreadable)
        case "action_failed":
            return (
                .trouble,
                o["action"] as? String == "pmset_displaysleepnow"
                    ? tr("화면을 잠그지 못함", "Couldn’t lock the screen")
                    : tr("절전 설정을 바꾸지 못함", "Couldn’t change the sleep setting")
            )
        case "panic", "watchdog", "unclean_exit":
            return (.trouble, tr("서비스가 비정상 종료됨", "The service stopped unexpectedly"))
        default: return (o["level"] as? String) == "ERROR" ? (.trouble, tr("오류", "Error")) : nil
        }
    }
}

extension Optional {
    /// What it was before, if anything.
    fileprivate mutating func replaced(by new: Wrapped) -> Wrapped? {
        defer { self = new }
        return self
    }
}
