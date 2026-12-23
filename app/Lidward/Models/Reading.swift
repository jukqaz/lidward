/// Something measured, with the same symbol and words wherever it is shown.
struct Reading: Equatable {
    let symbol: String
    let title: String
    /// For the panel, where the symbol stands for the title.
    let short: String
    let full: String
    var alert = false
}

extension DaemonStatus {
    /// What decides how long the Mac can stay on, for the panel. A value nobody
    /// can read is left out.
    var vitals: [Reading] { running ? [charge, heat, lid].compactMap { $0 } : [] }

    private var charge: Reading? {
        guard let battery else { return nil }
        let level = "\(battery)%"
        let detail =
            if power == "battery" {
                minutes.map { tr("\(Self.duration($0)) 남음", "\(Self.duration($0)) left") }
            } else if power != "AC" {
                String?.none
            } else if discharging {
                tr("줄어드는 중", "draining")
            } else {
                charging == true ? tr("충전 중", "charging") : tr("전원 연결됨", "plugged in")
            }
        let steps = [0, 25, 50, 75, 100].last { battery >= $0 } ?? 0
        return Reading(
            symbol: charging == true ? "battery.100percent.bolt" : "battery.\(steps)percent",
            title: tr("배터리", "Battery"),
            short: power == "battery"
                ? [level, minutes.map(Self.duration)].compactMap { $0 }.joined(separator: " · ") : level,
            full: [level, detail].compactMap { $0 }.joined(separator: " · "),
            alert: discharging && battery < choice.floor)
    }

    /// A number, and a word only once macOS itself warns.
    private var heat: Reading? {
        let warning = (thermalPressure ?? 0) > 2
        guard celsius != nil || warning else { return nil }
        let degrees = celsius.map { "\($0)°C" }
        func line(_ word: String, _ separator: String) -> String {
            [degrees, warning ? word : nil].compactMap { $0 }.joined(separator: separator)
        }
        return Reading(
            symbol: warning ? "thermometer.high" : "thermometer.medium", title: tr("배터리 온도", "Battery temperature"),
            short: line(tr("과열", "Too Hot"), " "), full: line(tr("macOS 과열 경고", "macOS heat warning"), " · "),
            alert: warning || phase == "thermal")
    }

    private var lid: Reading? {
        guard let lidClosed else { return nil }
        let word = lidClosed ? tr("닫힘", "Closed") : tr("열림", "Open")
        return Reading(symbol: "macbook", title: tr("덮개", "Lid"), short: word, full: word)
    }

    /// How hard the Mac works.
    var usage: Reading? {
        guard running, let watts else { return nil }
        let charger = power == "AC" ? chargerWatts : nil
        return Reading(
            symbol: "bolt", title: tr("Mac 전체 전력", "Power the Mac uses"), short: "\(watts)W",
            full: charger.map { tr("\(watts)W · 충전기 최대 \($0)W", "\(watts)W · charger up to \($0)W") } ?? "\(watts)W")
    }
}
