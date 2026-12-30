import Foundation
import System

final class StatusMonitor {
    private(set) var status = DaemonStatus()
    var changed: () -> Void = {}
    var replacing = false
    var started: ContinuousClock.Instant?
    private var watcher: DispatchSourceFileSystemObject?
    private var lastLoad = ContinuousClock.now

    @discardableResult func reload() -> Bool {
        lastLoad = .now
        var current = DaemonStatus.load()
        current.switchedOff = current.installed && !current.fresh && !replacing && LidwardCLI.switchedOff
        if current.fresh, !current.quitting { started = nil }
        let recent = started.map { $0.duration(to: .now) < .seconds(70) } ?? false
        current.starting = recent && current.installed && !current.fresh && !current.switchedOff
        guard current != status else { return false }
        if current.running != status.running {
            let silent = status.running
            AppLog.note(
                "service", silent ? "the service is silent" : "the service reports",
                silent && !replacing ? .warn : .info,
                ["version": current.version ?? "-", "switched_off": current.switchedOff])
        }
        status = current
        return true
    }

    func tick(urgent: Bool) -> Bool {
        let rearmed = watcher == nil
        if rearmed { watch() }
        guard rearmed || urgent || lastLoad.duration(to: .now) >= .seconds(15) else { return false }
        return reload()
    }

    func watch() {
        let folder = FilePath((statusPath as NSString).deletingLastPathComponent)
        guard let fd = try? FileDescriptor.open(folder, .readOnly, options: .eventOnly) else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd.rawValue, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            if !source.data.isDisjoint(with: [.delete, .rename]) {
                source.cancel()
                self.watcher = nil
            }
            if self.reload() { self.changed() }
        }
        source.setCancelHandler { try? fd.close() }
        source.resume()
        watcher = source
    }
}
