import Foundation

struct Usage: Equatable {
    var closed = 0.0
    var battery = 0.0
    var pauses = 0

    fileprivate struct Moment {
        var date: Date
        let on, closed, battery: Bool
    }
    private static let gap = 20 * 60.0

    fileprivate mutating func add(_ moment: Moment?, until date: Date, slept: Double = 0) {
        guard let moment, moment.on else { return }
        let seconds = max(0, min(date.timeIntervalSince(moment.date) - slept, Self.gap))
        if moment.closed { closed += seconds }
        if moment.battery { battery += seconds }
    }
}

struct LogEvent: Equatable {
    enum Kind: Equatable {
        case on, off, paused, slept, woke, updated, trouble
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
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var entries: [(date: Date, name: String, fields: [String: Any])] = []
        for line in output.split(separator: "\n") {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                let ts = o["timestamp"] as? String, let name = o["event"] as? String, !name.isEmpty
            else {
                complete = false
                continue
            }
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
        var requested: (Kind, String)?
        for entry in entries.enumerated().sorted(by: { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }) {
            let (date, name, fields) = entry.element
            events += around.changes(fields).map { LogEvent(date: date, kind: $0.0, title: $0.1) }
            if fields["by"] != nil { continue }
            let slept = (fields["slept_s"] as? Double) ?? 0
            usage.add(moment, until: date, slept: slept)
            moment?.date = date
            let flag = fields["sd"] as? String
            if name == "stop" {
                moment = nil
            } else if let phase = fields["phase"] as? String {
                if phase != "holding" { requested = nil }
                moment = .init(
                    date: date, on: phase == "holding" && flag != "0",
                    closed: fields["lid"] as? String == "closed",
                    battery: fields["power"] as? String == "battery")
            }
            if name == "start" {
                let next = fields["version"] as? String
                if let next, let version, next != version, LidwardVersion.isOlder(version, than: next) != nil {
                    events.append(
                        LogEvent(date: date, kind: .updated, title: tr("Updated to \(next)", "\(next) 버전으로 업데이트")))
                }
                version = next ?? version
                continue
            }
            var described = describe(name, fields)
            if flag == "0", ["holding", "conflict"].contains(name) {
                requested = described
                continue
            }
            if flag == "1", described == nil { described = requested.replaced(by: nil) }
            if name == "stop", described != nil { requested = describe("holding", fields) }
            guard let (kind, title) = described else { continue }
            var event = LogEvent(date: date, kind: kind, title: title)
            switch kind {
            case .paused:
                stop = event
                continue
            case .on, .off:
                guard awake != (kind == .on) else { continue }
                awake = kind == .on
                if kind == .off, let stop, date.timeIntervalSince(stop.date) < 60 {
                    event = stop
                    usage.pauses += 1
                }
                stop = nil
            case .woke:
                let again = events.last.map { $0.kind == .woke && date.timeIntervalSince($0.date) - slept < 600 }
                if again == true { events.removeLast() } else { asleep = 0 }
                asleep += slept
                if asleep >= 60 {
                    let time = DaemonStatus.duration(Int(asleep / 60))
                    event = LogEvent(
                        date: date, kind: kind, title: tr("\(title) (asleep \(time))", "\(title) (\(time) 절전)"))
                }
            default: break
            }
            if let last = events.last, last.title == event.title, date.timeIntervalSince(last.date) < 600 { continue }
            events.append(event)
        }
        usage.add(moment, until: now)
        return ReadResult(events: events.suffix(limit).reversed(), complete: complete, usage: usage)
    }

    private struct Around {
        var closed: Bool?
        var plugged: Bool?
        var displays: Int?

        mutating func changes(_ fields: [String: Any]) -> [(Kind, String)] {
            var changes: [(Kind, String)] = []
            let lid = ["closed": true, "open": false][fields["lid"] as? String]
            if let now = lid, let before = closed.replaced(by: now), now != before {
                changes.append((.lid(closed: now), now ? tr("Lid closed", "덮개 닫힘") : tr("Lid opened", "덮개 열림")))
            }
            let power = ["AC": true, "battery": false][fields["power"] as? String]
            if let now = power, let before = plugged.replaced(by: now), now != before {
                changes.append((.power(connected: now), now ? tr("Plugged in", "전원 연결됨") : tr("Unplugged", "전원 끊김")))
            }
            if let now = fields["external"] as? Int, let before = displays.replaced(by: now), now != before {
                changes.append(
                    (
                        .display,
                        now > before
                            ? tr("External display connected", "외장 화면 연결됨")
                            : tr("External display disconnected", "외장 화면 끊김")
                    ))
            }
            return changes
        }
    }

    private static func describe(_ event: String, _ o: [String: Any]) -> (Kind, String)? {
        let message = o["message"] as? String ?? ""
        switch event {
        case "holding": return (.on, tr("Turned on", "켜짐"))
        case "stop" where o["restarts"] as? Bool != false || o["phase"] as? String != "holding": return nil
        case "released", "stop": return (.off, tr("Turned off", "꺼짐"))
        case "sleep": return (.slept, tr("Asked to sleep", "절전 요청"))
        case "system_sleep": return (.woke, tr("Woke up", "깨어남"))
        case "thermal":
            return message.hasPrefix("thermal stop cleared") ? nil : (.paused, SafetyStop.heat.title)
        case "battery_low":
            let stop = o["pct"] as? Int == -1 ? SafetyStop.unreadBattery : .battery
            return message.hasPrefix("battery is safe") ? nil : (.paused, stop.title)
        case "closed_limit": return (.paused, SafetyStop.time.title)
        case "conflict": return (.trouble, tr("Turned on again after another app", "다른 앱이 꺼서 다시 켜짐"))
        case "display_lost": return (.trouble, DaemonStatus.screenMayTurnOff)
        case "settings_invalid": return (.trouble, DaemonStatus.settingsUnreadable)
        case "action_failed":
            return (
                .trouble,
                o["action"] as? String == "pmset_displaysleepnow"
                    ? tr("Couldn’t lock the screen", "화면을 잠그지 못함")
                    : tr("Couldn’t change the sleep setting", "절전 설정을 바꾸지 못함")
            )
        case "panic", "watchdog", "unclean_exit":
            return (.trouble, tr("The service stopped unexpectedly", "서비스가 비정상 종료됨"))
        default: return (o["level"] as? String) == "ERROR" ? (.trouble, tr("Error", "오류")) : nil
        }
    }
}

extension Optional {
    fileprivate mutating func replaced(by new: Wrapped?) -> Wrapped? {
        defer { self = new }
        return self
    }
}
