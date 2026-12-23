import CoreWLAN
import Network
import os

/// Reconnects Wi-Fi for a closed Mac that stays on. macOS reports the
/// connection and joins the network: nothing is sent, and no network name,
/// password or location is read.
final class WiFiKeeper {
    private static let logger = Logger(subsystem: "io.github.jukqaz.lidward.app", category: "wifi")

    private let queue = DispatchQueue(label: "io.github.jukqaz.lidward.wifi")
    private let reset: WiFiReset
    private var policy = WiFiPolicy()
    private var monitor: NWPathMonitor?
    private var connected = true

    init(_ preferences: Preferences) {
        let radio = WiFiReset.Radio {
            CWWiFiClient.shared().interface()?.powerOn()
        } turn: {
            try CWWiFiClient.shared().interface()?.setPower($0)
        }
        reset = WiFiReset(radio, mark: ({ preferences.wifiIsOff }, { preferences.wifiIsOff = $0 }))
    }

    /// Turns on what an earlier run left off.
    func start() { queue.async { self.finish() } }

    /// Before the app ends.
    func stop() { queue.sync { _ = reset.turnOn() } }

    func tick(enabled: Bool, needed: Bool) {
        watch(enabled)
        guard policy.shouldReset(needed: enabled && needed, connected: connected) else { return }
        queue.async {
            let off = self.reset.turnOff()
            Self.logger.notice("no connection; Wi-Fi turned off to reconnect: \(off, privacy: .public)")
            self.queue.asyncAfter(deadline: .now() + 3) { self.finish() }
        }
    }

    private func finish() {
        if !reset.turnOn() { queue.asyncAfter(deadline: .now() + 5) { self.finish() } }
    }

    private func watch(_ on: Bool) {
        guard on != (monitor != nil) else { return }
        monitor?.cancel()
        (monitor, connected) = (on ? NWPathMonitor() : nil, true)
        monitor?.pathUpdateHandler = { [weak self] in self?.connected = $0.status != .unsatisfied }
        monitor?.start(queue: .main)
    }
}
