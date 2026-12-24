import CoreWLAN
import Network

/// Reconnects Wi-Fi for a Mac that stays on. macOS reports the
/// connection and joins the network: nothing is sent, and no network name,
/// password or location is read.
final class WiFiKeeper {
    private let queue = DispatchQueue(label: "io.github.jukqaz.lidward.wifi")
    private let reset: WiFiReset
    private var policy = WiFiPolicy()
    private var monitor: NWPathMonitor?
    private var connected = true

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

    /// Turns on what an earlier run left off.
    func start() { queue.async { self.finish() } }

    /// Before the app ends. If macOS takes too long, the next run does it.
    func stop() {
        let done = DispatchGroup()
        queue.async(group: done) { _ = self.reset.turnOn() }
        _ = done.wait(timeout: .now() + 5)
    }

    /// `minutes` without a connection; 0 is never.
    func tick(after minutes: Int, needed: Bool) {
        watch(minutes > 0)
        guard policy.shouldReset(after: minutes, needed: minutes > 0 && needed, connected: connected) else { return }
        queue.async {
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
        monitor?.pathUpdateHandler = { [weak self] in
            let connected = $0.status != .unsatisfied
            if connected != self?.connected { AppLog.note("wifi", connected ? "connected" : "no connection") }
            self?.connected = connected
        }
        monitor?.start(queue: .main)
    }
}
