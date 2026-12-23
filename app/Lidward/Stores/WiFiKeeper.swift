import CoreWLAN
import Network
import os

/// Reconnects Wi-Fi for a Mac that stays on. macOS reports the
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
        reset = WiFiReset(radio, mark: ({ preferences.wifiOffAt }, { preferences.wifiOffAt = $0 }))
    }

    /// Turns on what an earlier run left off.
    func start() { queue.async { self.finish() } }

    /// Before the app ends. If macOS takes too long, the next run does it.
    func stop() {
        let done = DispatchGroup()
        queue.async(group: done) { _ = self.reset.turnOn() }
        _ = done.wait(timeout: .now() + 5)
    }

    func tick(_ options: Options, needed: Bool) {
        watch(options.wifi)
        guard
            policy.shouldReset(
                needed: options.wifi && needed, connected: connected, after: options.wifiAfter,
                again: options.wifiAgain)
        else { return }
        queue.async {
            Self.logger.notice("no connection; turning Wi-Fi off and on")
            self.reset.turnOff()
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
        // Only a clear “no connection” counts. Restarting a working network
        // would be worse than waiting.
        monitor?.pathUpdateHandler = { [weak self] in self?.connected = $0.status != .unsatisfied }
        monitor?.start(queue: .main)
    }
}
