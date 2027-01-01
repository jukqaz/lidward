import CryptoKit
import Foundation

struct Report: Equatable {
    static let size = 60 * 1024

    private static let events: Set<String> = [
        "abandoned", "action", "action_failed", "app_quit", "app_start", "battery_low", "brightness", "changed",
        "choice", "clock_jump", "closed_limit", "conditions", "conflict", "display_check", "display_hold",
        "display_lost", "displays", "end_cancelled", "flag_retry", "guard", "guard_release", "holding", "io",
        "lid_opened", "linger", "locked", "login", "mac", "network", "notice", "options", "panic", "power",
        "rate_limited", "recovered", "released", "removed", "service", "service_install", "settings_invalid", "sleep",
        "start", "status", "stop", "system_sleep", "thermal", "time_up", "trace", "unclean_exit", "update", "watchdog",
        "wifi",
    ]
    private static let fields: Set<String> = [
        "action", "after_s", "amperage", "awake_s", "away", "backtrace", "celsius", "charging", "chosen",
        "clamshell_sleeps", "conflicts", "delta_s", "detail", "discharging", "display_held", "dry_run", "error",
        "errors", "external", "held", "idle_s", "lid", "location", "macos", "model", "options", "owned", "pct", "phase",
        "power", "prev_version", "process", "reason", "restarts", "result", "same_boot", "sd", "slept_s", "stalled_ms",
        "suppressed", "switched_off", "target", "then", "thermal", "version", "watts",
    ]

    let line: String
    let date: Date

    init?(_ text: some StringProtocol, id: String?, version: String, macOS: String) {
        guard let found = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
            let stamp = found["timestamp"] as? String, let event = found["event"] as? String,
            let date = (try? Self.clock.parse(stamp)) ?? (try? Date.ISO8601FormatStyle().parse(stamp)),
            event == "crash" || id != nil && Self.events.contains(event)
        else { return nil }
        var line: [String: Any] = [:]
        for (name, value) in found where Self.fields.contains(name) { line[name] = Self.plain(value) }
        for (name, value) in found["seen"] as? [String: Any] ?? [:] { line["seen_" + name] = Self.plain(value) }
        line["frames"] = (found["frames"] as? [String]).map { String($0.joined(separator: "\n").prefix(4000)) }
        line["msg"] = (found["message"] as? String).map(Self.hide)
        line["level"] = (found["level"] as? String)?.lowercased()
        line["part"] = event == "crash" ? "crash" : found["by"] as? String ?? "service"
        let version = event == "crash" ? found["version"] as? String ?? "" : version
        line.merge(
            [
                "time": date.formatted(Self.clock), "event": event, "app": "lidward",
                "ver": version.isEmpty ? "unknown" : version,
                "os": macOS, "seq": 0,
            ]) { $1 }
        if event != "crash" { line["id"] = id }
        guard let data = Self.json(line) else { return nil }
        line["run"] = SHA256.hash(data: data).prefix(8).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        guard let data = Self.json(line) else { return nil }
        (self.line, self.date) = (String(decoding: data, as: UTF8.self), date)
    }

    static func batches(_ reports: [Report]) -> [[Report]] {
        var (all, size) = ([[Report]](), Self.size)
        for report in reports {
            let more = report.line.utf8.count + 1
            let full = size + more > Self.size || (all.last?.count ?? 0) >= 400
            if full, report.date != all.last?.last?.date {
                all.append([])
                size = 0
            }
            all[all.count - 1].append(report)
            size += more
        }
        return all
    }

    private static let clock = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private static func json(_ line: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func plain(_ value: Any) -> Any? {
        switch value {
        case let number as NSNumber: number
        case let text as String: hide(text)
        case let list as [String]: hide(list.joined(separator: ", "))
        default: nil
        }
    }

    static func hide(_ text: String) -> String {
        String(
            text.replacing(
                #/(?:~|/(?:Users|home|Volumes|private|var|tmp|opt|Applications|Library)\b)/[^\n]*?(?=: |\n|$)/#,
                with: "<path>"
            )
            .replacing(#/[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+/#, with: "***")
            .prefix(1000))
    }
}
