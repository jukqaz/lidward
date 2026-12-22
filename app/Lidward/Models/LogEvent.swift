import Foundation

/// Only known descriptions go into the menu. Keep raw diagnostics in the local log.
struct LogEvent: Equatable {
    let date: Date
    let title: String

    struct ReadResult: Equatable {
        let events: [LogEvent]
        let complete: Bool
        var refreshFailed = false
    }

    static func read(_ output: String, commandOK: Bool = true) -> ReadResult {
        var complete = commandOK
        let seconds = ISO8601DateFormatter()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var events: [LogEvent] = []
        for line in output.split(separator: "\n") {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                let ts = o["timestamp"] as? String, let date = iso.date(from: ts) ?? seconds.date(from: ts),
                let event = o["event"] as? String, !event.isEmpty
            else {
                complete = false
                continue
            }
            guard let title = describe(event, o) else { continue }
            events.append(LogEvent(date: date, title: title))
        }
        var latest: [LogEvent] = []
        for item in events.reversed().sorted(by: { $0.date > $1.date }) {
            if let last = latest.last, last.title == item.title, last.date.timeIntervalSince(item.date) < 600 {
                continue
            }
            latest.append(item)
            if latest.count == 5 { break }
        }
        return ReadResult(events: latest, complete: complete)
    }

    private static func describe(_ event: String, _ o: [String: Any]) -> String? {
        let message = o["message"] as? String ?? ""
        switch event {
        case "power":
            if message.hasSuffix("AC") { return "전원 연결됨" }
            return message.hasSuffix("battery") ? "배터리로 전환" : "전원 확인 불가"
        case "holding": return "잠자기 방지 요청"
        case "released": return "잠자기 방지 해제"
        case "sleep": return "Mac 잠자기 요청"
        case "system_sleep": return "Mac이 잠자기에서 깨어남"
        case "end_cancelled": return "잠자기 요청 취소"
        case "thermal": return message.hasPrefix("thermal stop cleared") ? "발열 보호 해제" : "발열 보호 시작"
        case "battery_low": return message.hasPrefix("battery is safe") ? "배터리 보호 해제" : "배터리 보호 시작"
        case "display_lost": return "화면 유지 중단"
        case "conflict": return "잠자기 설정 충돌"
        case "flag_retry": return "잠자기 설정 재시도"
        case "settings_invalid": return "서비스 설정 오류"
        case "action_failed":
            switch o["action"] as? String {
            case "display_assertion": return "화면 유지 설정 실패"
            case "pmset_sleepnow": return "잠자기 요청 실패"
            case "pmset_disablesleep": return "잠자기 설정 실패"
            default: return "전원 관리 요청 실패"
            }
        case "start": return "서비스 시작"
        case "stop": return "서비스 종료"
        case "panic", "watchdog", "unclean_exit": return "서비스 비정상 종료 감지"
        case "io": return "기록 저장 실패"
        case "recovered": return "서비스 오류 복구"
        default: return (o["level"] as? String) == "ERROR" ? "서비스 오류" : nil
        }
    }
}
