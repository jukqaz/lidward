import Foundation

/// Other apps and tools that keep the Mac awake while the lid is open. The
/// bundled CLI reads them from macOS and leaves out macOS's own services.
enum OtherApps {
    static func read() -> [String]? {
        let r = LidwardCLI.others()
        guard r.ok, let paths = try? JSONDecoder().decode([String].self, from: Data(r.output.utf8)) else { return nil }
        return Array(paths.filter { $0.hasPrefix("/") }.prefix(6))
    }

    /// The name Finder shows.
    static func name(_ path: String) -> String {
        guard path.hasSuffix(".app") else { return (path as NSString).lastPathComponent }
        let shown = FileManager.default.displayName(atPath: path)
        return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
    }
}
