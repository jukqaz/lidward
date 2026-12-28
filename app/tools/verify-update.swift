import Foundation

@main
enum VerifyUpdate {
    private static let publishedKey = "yGcy5PM2UuNcUK7ZkF8QX1uTgS/0DGSVF6NVgvdQQeI="

    static func main() {
        do {
            try verify()
        } catch {
            fputs("Update verification failed: \(error)\n", stderr)
            exit(1)
        }
    }

    static func verify() throws {
        let args = CommandLine.arguments
        guard args.count == 4 else { throw AppUpdate.Failure.format }
        let version = args[2]
        let directory = URL(fileURLWithPath: args[3], isDirectory: true)
        let publicFile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Lidward/UpdateKey.pub")
        let key = try String(contentsOf: publicFile, encoding: .utf8)
        guard key == publishedKey else {
            print("This Mac’s signing key is not the one published versions trust.")
            throw AppUpdate.Failure.untrusted
        }
        let github = AppUpdate.GitHub()
        let latest = try github.latest()
        let release: AppUpdate.Release
        let previous: String
        if args[1] == "check" {
            guard let latest, latest.tagName == "v" + version else { throw AppUpdate.Failure.format }
            release = latest
            previous = "0.0.0"
            guard try !release.available(after: version) else { throw AppUpdate.Failure.format }
            try github.download(release, into: directory)
        } else {
            let assets = try [AppUpdate.archive, AppUpdate.signature].map { name in
                let info = try directory.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey])
                return AppUpdate.Release.Asset(name: name, size: info.fileSize ?? 0)
            }
            release = .init(tagName: "v" + version, draft: false, prerelease: false, assets: assets)
            previous = latest?.version ?? "0.0.0"
        }
        _ = try AppUpdate.unpack(in: directory, release: release, current: previous, key: key)
        print("Verified \(release.tagName) with the Lidward updater.")
    }
}
