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
            if message.hasSuffix("AC") { return tr("전원 연결됨", "Power connected") }
            return message.hasSuffix("battery")
                ? tr("배터리로 전환", "Switched to battery") : tr("전원 확인 불가", "Power state unknown")
        case "holding": return tr("잠자기 방지 요청", "Asked to stay awake")
        case "released": return tr("잠자기 방지 해제", "Sleep allowed")
        case "sleep": return tr("Mac 잠자기 요청", "Asked Mac to sleep")
        case "system_sleep": return tr("Mac이 잠자기에서 깨어남", "Mac woke from sleep")
        case "end_cancelled": return tr("잠자기 요청 취소", "Sleep request cancelled")
        case "thermal":
            return message.hasPrefix("thermal stop cleared")
                ? tr("발열 보호 해제", "Cooled down") : tr("발열 보호 시작", "Paused by heat")
        case "battery_low":
            return message.hasPrefix("battery is safe")
                ? tr("배터리 보호 해제", "Battery recovered") : tr("배터리 보호 시작", "Paused by low battery")
        case "closed_limit": return tr("덮개 닫힘 4시간 제한", "4-hour closed limit reached")
        case "conditions": return tr("조건 변경", "Conditions changed")
        case "task":
            guard let name = o["name"] as? String, !name.isEmpty else { return tr("작업 끝남", "Task ended") }
            return tr("작업 시작 · \(name.prefix(24))", "Task started · \(name.prefix(24))")
        case "display_lost": return tr("화면 유지 중단", "Screen hold lost")
        case "conflict": return tr("잠자기 설정 충돌", "Sleep setting conflict")
        case "flag_retry": return tr("잠자기 설정 재시도", "Retried sleep setting")
        case "settings_invalid": return tr("조건 설정 오류", "Conditions unreadable")
        case "action_failed":
            switch o["action"] as? String {
            case "display_assertion": return tr("화면 유지 설정 실패", "Screen hold failed")
            case "pmset_sleepnow": return tr("잠자기 요청 실패", "Sleep request failed")
            case "pmset_disablesleep": return tr("잠자기 설정 실패", "Sleep setting failed")
            default: return tr("전원 관리 요청 실패", "Power request failed")
            }
        case "start": return tr("서비스 시작", "Service started")
        case "stop": return tr("서비스 종료", "Service stopped")
        case "panic", "watchdog", "unclean_exit": return tr("서비스 비정상 종료 감지", "Service stopped unexpectedly")
        case "io": return tr("기록 저장 실패", "Couldn’t save a record")
        case "recovered": return tr("서비스 오류 복구", "Service recovered")
        default: return (o["level"] as? String) == "ERROR" ? tr("서비스 오류", "Service error") : nil
        }
    }
}
