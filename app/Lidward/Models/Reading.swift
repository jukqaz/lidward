struct Reading: Equatable {
    let symbol: Icon
    let title: String
    let short: String
    let full: String
    var alert = false
}

extension DaemonStatus {
    var vitals: [Reading] { running ? [charge, heat, lid].compactMap { $0 } : [] }

    private var charge: Reading? {
        guard let battery else { return nil }
        let level = "\(battery)%"
        let charging = power != "battery" && charging == true
        let minutes = power == "battery" && self.charging != true ? minutes : nil
        let detail =
            if power == "battery" {
                minutes.map { tr("\(Self.duration($0)) 남음", "\(Self.duration($0)) left") }
            } else if power != "AC" {
                String?.none
            } else if discharging {
                tr("줄어드는 중", "draining")
            } else {
                charging ? tr("충전 중", "charging") : tr("전원 연결됨", "plugged in")
            }
        return Reading(
            symbol: power == "AC" ? .powered : .battery(battery),
            title: tr("배터리", "Battery"),
            short: power == "battery"
                ? [level, minutes.map(Self.duration)].compactMap { $0 }.joined(separator: " · ") : level,
            full: [level, detail].compactMap { $0 }.joined(separator: " · "),
            alert: discharging && battery < choice.floor)
    }

    private var heat: Reading? {
        let degrees = celsius.map { "\($0)°C" }
        guard let short = degrees ?? (overheated ? tr("과열", "Too Hot") : nil) else { return nil }
        let warning = overheated ? tr("macOS 과열 경고", "macOS heat warning") : nil
        return Reading(
            symbol: .temperature,
            title: tr("배터리 온도", "Battery temperature"), short: short,
            full: [degrees, warning].compactMap { $0 }.joined(separator: " · "), alert: overheated || phase == "thermal"
        )
    }

    private var lid: Reading? {
        guard let lidClosed else { return nil }
        let word = lidClosed ? tr("닫힘", "Closed") : tr("열림", "Open")
        return Reading(symbol: lidClosed ? .closed : .open, title: tr("덮개", "Lid"), short: word, full: word)
    }
}
