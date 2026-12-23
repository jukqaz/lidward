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
    /// What decides how long the Mac can stay on. A value nobody can read is
    /// left out.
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
            title: tr("배터리", "Battery"), short: level,
            full: [level, detail].compactMap { $0 }.joined(separator: " · "),
            alert: discharging && battery < choice.floor)
    }

    private var heat: Reading? {
        guard let thermalPressure else { return nil }
        let (word, level) =
            switch thermalPressure {
            case ..<1: (tr("정상", "Normal"), "low")
            case 1: (tr("따뜻함", "Warm"), "medium")
            case 2: (tr("뜨거움", "Hot"), "high")
            default: (tr("과열", "Too Hot"), "high")
            }
        return Reading(
            symbol: "thermometer.\(level)", title: tr("온도", "Temperature"),
            short: celsius.map { "\($0)° \(word)" } ?? word,
            full: celsius.map { tr("\(word) · 배터리 \($0)°C", "\(word) · battery \($0)°C") } ?? word,
            alert: thermalPressure > 2)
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
            symbol: "bolt", title: tr("전력 사용", "Power use"), short: "\(watts)W",
            full: charger.map { tr("\(watts)W · 충전기 \($0)W", "\(watts)W · \($0)W charger") } ?? "\(watts)W")
    }
}
