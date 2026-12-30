import Foundation

enum LogExport {
    static var fileName: String {
        let day = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        return "Lidward \(day).log"
    }

    static func text(_ log: LidwardCLI.Result, macOS: LidwardCLI.Result, crashes: [String], since: Date) -> String {
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var lines: [(date: Date, text: String)] = []
        let own = log.output.replacing(NSHomeDirectory(), with: "~").split(separator: "\n")
        for line in own + crashes.map({ $0[...] }) {
            let fields = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            let date = (fields?["timestamp"] as? String).flatMap { try? iso.parse($0) }
            lines.append((date ?? lines.last?.date ?? since, String(line)))
        }
        let kinds = Set("SWD".utf8)
        for line in macOS.output.utf8.split(separator: UInt8(ascii: "\n"))
        where line.dropFirst(26).first.map(kinds.contains) == true {
            guard
                let found = Substring(line).prefixMatch(
                    of: #/([-0-9]{10}) ([:0-9]{8}) ([-+]\d\d)(\d\d) (Sleep|Wake|DarkWake) *\t(.+)/#)
            else { continue }
            let (_, day, time, hours, minutes, event, message) = found.output
            let stamp = "\(day)T\(time).000\(hours):\(minutes)"
            guard let date = try? iso.parse(stamp), date >= since,
                let json = try? JSONSerialization.data(
                    withJSONObject: [
                        "timestamp": stamp, "by": "macos", "event": String(event),
                        "message": message.trimmingCharacters(in: .whitespaces),
                    ], options: .sortedKeys)
            else { continue }
            lines.append((date, String(decoding: json, as: UTF8.self)))
        }
        for (read, what) in [(log, "part of the log"), (macOS, "what macOS noted about sleep")] where !read.ok {
            let head = #"{"timestamp":"\#(Date.now.formatted(iso))","by":"app","event":"export","level":"WARN","#
            lines.append((.now, head + #""message":"\#(what) is missing"}"#))
        }
        let sorted = lines.enumerated().sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }
        return sorted.map { $0.element.text + "\n" }.joined()
    }
}
