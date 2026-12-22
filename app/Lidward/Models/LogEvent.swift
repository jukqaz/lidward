import Foundation

/// The few changes a person cares about. Raw diagnostics stay in the log.
struct LogEvent: Equatable {
    enum Kind { case on, off, paused, slept, woke, updated, trouble }

    let date: Date
    let kind: Kind
    let title: String

    struct ReadResult: Equatable {
        let events: [LogEvent]
        let complete: Bool
    }

    static let limit = 8

    static func read(_ output: String, commandOK: Bool = true) -> ReadResult {
        var complete = commandOK
        let seconds = ISO8601DateFormatter()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var entries: [(date: Date, name: String, fields: [String: Any])] = []
        for line in output.split(separator: "\n") {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                let ts = o["timestamp"] as? String, let date = iso.date(from: ts) ?? seconds.date(from: ts),
                let name = o["event"] as? String, !name.isEmpty
            else {
                complete = false
                continue
            }
            entries.append((date, name, o))
        }
        var events: [LogEvent] = []
        var awake: Bool?
        var stop: LogEvent?
        var version: String?
        for entry in entries.enumerated().sorted(by: { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }) {
            let (date, name, fields) = entry.element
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
                if kind == .off, let stop, date.timeIntervalSince(stop.date) < 60 { event = stop }
                stop = nil
            default: break
            }
            if let last = events.last, last.title == event.title, date.timeIntervalSince(last.date) < 600 { continue }
            events.append(event)
        }
        return ReadResult(events: events.suffix(limit).reversed(), complete: complete)
    }

    private static func describe(_ event: String, _ o: [String: Any]) -> (Kind, String)? {
        let message = o["message"] as? String ?? ""
        switch event {
        case "holding": return (.on, tr("켜짐", "Turned on"))
        case "released": return (.off, tr("꺼짐", "Turned off"))
        case "sleep": return (.slept, tr("절전", "Went to sleep"))
        case "system_sleep": return (.woke, tr("깨어남", "Woke up"))
        case "thermal":
            return message.hasPrefix("thermal stop cleared") ? nil : (.paused, tr("과열로 중지", "Paused: too hot"))
        case "battery_low":
            return message.hasPrefix("battery is safe") ? nil : (.paused, tr("배터리 부족으로 중지", "Paused: low battery"))
        case "closed_limit": return (.paused, tr("4시간이 지나 중지", "Paused after 4 hours"))
        case "conflict": return (.trouble, tr("다른 앱이 꺼서 다시 켬", "Turned on again after another app"))
        case "display_lost": return (.trouble, tr("화면 절전 방지 끊김", "Screen hold lost"))
        case "settings_invalid": return (.trouble, tr("설정 읽기 실패", "Couldn’t read settings"))
        case "action_failed": return (.trouble, tr("설정 실패", "Couldn’t apply a setting"))
        case "panic", "watchdog", "unclean_exit": return (.trouble, tr("갑자기 종료됨", "Stopped unexpectedly"))
        case "io": return (.trouble, tr("기록 저장 실패", "Couldn’t save a record"))
        default: return (o["level"] as? String) == "ERROR" ? (.trouble, tr("오류", "Error")) : nil
        }
    }
}
