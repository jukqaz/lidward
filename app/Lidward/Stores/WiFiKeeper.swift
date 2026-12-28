import CoreWLAN
import Network

final class WiFiKeeper {
    private let queue = DispatchQueue(label: "io.github.jukqaz.lidward.wifi")
    private let reset: WiFiReset
    private var policy = WiFiPolicy()
    private let monitor = NWPathMonitor()
    private var network: String?
    private var known = false

    init(_ preferences: Preferences) {
        let radio = WiFiReset.Radio {
            CWWiFiClient.shared().interface()?.powerOn()
        } turn: {
            do {
                try CWWiFiClient.shared().interface()?.setPower($0)
            } catch {
                AppLog.note("wifi", "turning it \($0 ? "on" : "off") failed: \(error.localizedDescription)", .error)
                throw error
            }
        }
        reset = WiFiReset(
            radio,
            mark: (
                { preferences.wifiOffAt },
                {
                    preferences.wifiOffAt = $0
                    AppLog.note("wifi", $0 == nil ? "the restart is over" : "turning it off and on")
                }
            ))
    }

    func start() {
        queue.async { self.finish() }
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let kinds: [(NWInterface.InterfaceType, String)] = [(.wiredEthernet, "Ethernet"), (.wifi, "Wi-Fi")]
            let kind = kinds.first { path.usesInterfaceType($0.0) }?.1 ?? "another way"
            let now = path.status == .unsatisfied ? nil : kind
            guard !known || now != network else { return }
            (network, known) = (now, true)
            AppLog.note("network", now.map { "connected by \($0)" } ?? "no connection")
        }
        monitor.start(queue: .main)
    }

    func stop() {
        let done = DispatchGroup()
        queue.async(group: done) { _ = self.reset.turnOn() }
        _ = done.wait(timeout: .now() + 5)
    }

    func tick(after minutes: Int, needed: Bool) {
        let connected = network != nil || !known
        guard policy.shouldReset(after: minutes, needed: minutes > 0 && needed, connected: connected) else { return }
        queue.async {
            self.reset.turnOff()
            self.queue.asyncAfter(deadline: .now() + 3) { self.finish() }
        }
    }

    private func finish() {
        if !reset.turnOn() { queue.asyncAfter(deadline: .now() + 5) { self.finish() } }
    }
}
