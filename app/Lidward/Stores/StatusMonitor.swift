import Foundation
import System

/// Follows the status file the service rewrites. It replaces the file, so
/// this watches the folder and arms itself again if the folder goes away.
final class StatusMonitor {
    private(set) var status = DaemonStatus()
    var changed: () -> Void = {}
    /// The app replaces the service, so a silent one is no trouble.
    var replacing = false
    private var watcher: DispatchSourceFileSystemObject?
    private var lastLoad = ContinuousClock.now

    /// Whether the status differs from the last one.
    @discardableResult func reload() -> Bool {
        lastLoad = .now
        let current = DaemonStatus.load()
        guard current != status else { return false }
        if current.running != status.running {
            let silent = status.running
            AppLog.note(
                "service", silent ? "the service is silent" : "the service reports",
                silent && !replacing ? .warn : .info,
                ["version": current.version ?? "-"])
        }
        status = current
        return true
    }

    /// Called every second. File events do the work; this only notices a
    /// silent service, a missing folder or a report that went stale.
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
            // Heartbeats and temporary files don't imply a new state.
            if self.reload() { self.changed() }
        }
        source.setCancelHandler { try? fd.close() }
        source.resume()
        watcher = source
    }
}
