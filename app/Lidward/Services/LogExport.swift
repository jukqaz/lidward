import Foundation

/// The log of the last 7 days in one file, to find out later or on another Mac
/// what happened.
enum LogExport {
    static var fileName: String {
        let day = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        return "Lidward \(day).log"
    }

    /// What Lidward did and, in between, when macOS says the Mac slept and woke.
    static func text(_ log: String, macOS: String, since: Date) -> String {
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var lines: [(date: Date, text: String)] = []
        for line in log.replacing(NSHomeDirectory(), with: "~").split(separator: "\n") {
            let fields = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            let date = (fields?["timestamp"] as? String).flatMap { try? iso.parse($0) }
            // What can't be read stays where it was.
            lines.append((date ?? lines.last?.date ?? since, String(line)))
        }
        // macOS keeps about 40,000 lines, and nearly all of them name apps. The
        // kind stands after the time, and only three of them are wanted.
        let kinds = Set("SWD".utf8)
        for line in macOS.utf8.split(separator: UInt8(ascii: "\n"))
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
        let sorted = lines.enumerated().sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }
        return sorted.map { $0.element.text + "\n" }.joined()
    }
}
