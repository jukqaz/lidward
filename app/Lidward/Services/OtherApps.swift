import Foundation

enum OtherApps {
    static func read() -> [String]? {
        let r = LidwardCLI.others()
        guard r.ok, let paths = try? JSONDecoder().decode([String].self, from: Data(r.output.utf8)) else { return nil }
        return Array(paths.prefix(6))
    }

    static func name(_ path: String) -> String {
        guard path.hasSuffix(".app") else { return (path as NSString).lastPathComponent }
        let shown = FileManager.default.displayName(atPath: path)
        return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
    }
}
