import CryptoKit
import Foundation

/// Only signed releases from the personal repository can enter the update path.
enum AppUpdate {
    static let repository = "jukqaz/lidward"
    static let archive = "Lidward-macOS-arm64.zip"
    static let signature = archive + ".sig"
    static let keyName = BundleInfo.CodingKeys.updateKey.rawValue
    static let bundleID = "io.github.jukqaz.lidward.app"
    static let maxBytes = 16 * 1024 * 1024

    enum Failure: Error {
        case missingTool, login, network, format, incompatible, untrusted, file, launch, restore
        var message: String {
            switch self {
            case .missingTool: "업데이트에 필요한 GitHub 도구가 없습니다. 앱은 계속 사용할 수 있습니다."
            case .login: "개인 깃허브 계정의 로그인과 저장소 접근 권한을 확인하세요."
            case .network: "새 버전을 확인하지 못했습니다. 잠시 후 다시 시도하세요."
            case .format: "배포 파일이 없거나 버전 정보가 맞지 않습니다."
            case .incompatible: "이 Mac에서 실행할 수 없는 버전입니다."
            case .untrusted: "배포 파일이 안전한지 확인할 수 없어 설치를 중단했습니다."
            case .file: "앱을 교체하지 못했습니다. 저장 공간과 쓰기 권한을 확인하세요."
            case .launch: "새 앱을 열지 못해 이전 버전으로 되돌렸습니다. 원인을 확인한 뒤 ‘업데이트 확인…’에서 다시 설치할 수 있습니다."
            case .restore: "앱을 복원하지 못했습니다. Lidward를 다시 설치해 주세요."
            }
        }
    }

    struct Release: Decodable {
        let tagName: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        struct Asset: Decodable {
            let name: String
            let size: Int
        }
        var version: String { tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName }

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft, prerelease, assets
        }

        func available(after current: String) throws -> Bool {
            guard !draft, !prerelease, let newer = LidwardVersion.isOlder(current, than: version) else {
                throw Failure.format
            }
            guard newer else { return false }
            for (name, limit) in [(archive, maxBytes), (signature, 128)] {
                let matches = assets.filter { $0.name == name }
                guard matches.count == 1, (1...limit).contains(matches[0].size) else { throw Failure.format }
            }
            return true
        }
    }

    /// Delegate private-repository authentication to gh. Never request or persist a token.
    struct GitHub {
        var run: ([String]) throws -> LidwardCLI.Result = { args in
            let tool = "/opt/homebrew/bin/gh"
            guard FileManager.default.isExecutableFile(atPath: tool) else { throw Failure.missingTool }
            let env = [
                "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "GH_HOST": "github.com", "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1",
                "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1",
            ]
            return LidwardCLI.exec(tool, args, timeout: 60, environment: env)
        }

        private func checkAccount() throws {
            let account = try run([
                "auth", "status", "--hostname", "github.com", "--active", "--json", "hosts",
                "--jq", #".hosts["github.com"][] | select(.active) | .login"#,
            ])
            guard !account.timedOut else { throw Failure.network }
            guard account.ok, account.output == "jukqaz" else { throw Failure.login }
        }

        func latest() throws -> Release? {
            try checkAccount()
            let result = try run(["api", "repos/\(repository)/releases/latest"])
            if result.ok {
                guard let release = try? JSONDecoder().decode(Release.self, from: Data(result.output.utf8))
                else { throw Failure.format }
                return release
            }
            // GitHub uses 404 both for an empty release list and an inaccessible repository.
            if result.output.contains("HTTP 404") {
                let list = try run(["api", "repos/\(repository)/releases?per_page=1", "--jq", "length"])
                if list.ok, Int(list.output) != nil { return nil }
                if list.output.contains("HTTP 404") || list.output.contains("HTTP 401") { throw Failure.login }
            }
            if result.output.contains("HTTP 401") { throw Failure.login }
            throw Failure.network
        }

        func download(_ release: Release, into directory: URL) throws {
            try checkAccount()
            let result = try run([
                "release", "download", release.tagName, "--repo", "github.com/\(repository)",
                "--pattern", archive, "--pattern", signature, "--dir", directory.path,
            ])
            guard result.ok else { throw Failure.network }
        }
    }
}

extension AppUpdate {
    /// The daemon snapshot can predate a lid/power change. Compare it with
    /// fresh macOS readings before the download and again before the exchange.
    static func liveAllowsReplacement(_ result: LidwardCLI.Result) -> Bool {
        struct Report: Decodable {
            struct Reading: Decodable, Equatable {
                let power: String
                let lidClosed, sleepDisabled: Bool
            }
            let running: Bool
            let daemon: Reading
            let live: Reading
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard result.ok, !result.timedOut,
            let report = try? decoder.decode(Report.self, from: Data(result.output.utf8))
        else { return false }
        let live = report.live
        return report.running && live.power == "AC" && live == report.daemon && (!live.lidClosed || live.sleepDisabled)
    }

    /// The signing key is pinned in the trusted local build. Check the archive
    /// before asking macOS to unpack it. Only the public key travels with the app.
    static func unpack(in directory: URL, release: Release, current: String, key: String) throws -> URL {
        guard try release.available(after: current) else { throw Failure.format }
        func read(_ name: String) throws -> Data {
            let file = directory.appendingPathComponent(name)
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink == false,
                let count = values.fileSize, count == release.assets.first(where: { $0.name == name })?.size
            else { throw Failure.format }
            return try Data(contentsOf: file)
        }
        guard let publicData = Data(base64Encoded: key),
            let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicData),
            let encoded = String(data: try read(signature), encoding: .utf8),
            let signed = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)),
            publicKey.isValidSignature(signed, for: try read(archive))
        else { throw Failure.untrusted }

        let app = directory.appendingPathComponent("Lidward.app")
        let zip = directory.appendingPathComponent(archive)
        guard !FileManager.default.fileExists(atPath: app.path),
            LidwardCLI.exec("/usr/bin/ditto", ["-x", "-k", zip.path, directory.path]).ok
        else { throw Failure.file }
        try validate(app, version: release.version, key: key)
        return app
    }

    static func validate(_ app: URL, version: String, key: String) throws {
        let cli = app.appendingPathComponent("Contents/MacOS/lidward-cli")
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard app.resolvingSymlinksInPath() == app.standardizedFileURL,
            let data = try? Data(contentsOf: plist),
            let info = try? PropertyListDecoder().decode(BundleInfo.self, from: data),
            info.identifier == bundleID, info.executable == "Lidward",
            info.build == version, info.shortVersion == version,
            info.updateKey == key,
            FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/Lidward").path)
        else { throw Failure.format }
        guard let os = OperatingSystemVersion(info.minimumSystem), ProcessInfo.processInfo.isOperatingSystemAtLeast(os)
        else { throw Failure.incompatible }
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [.isSymbolicLinkKey])
        guard let files else { throw Failure.file }
        for case let file as URL in files {
            if try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != false {
                throw Failure.untrusted
            }
        }
        guard LidwardCLI.exec("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]).ok,
            LidwardCLI.exec(
                "/usr/bin/codesign", ["--verify", "--strict", "-R=identifier \"io.github.jukqaz.lidward\"", cli.path]
            ).ok
        else { throw Failure.untrusted }
        let service = LidwardCLI.exec(cli.path, ["--version"], timeout: 5)
        guard service.ok, service.output == "lidward \(version)" else { throw Failure.format }
    }

    /// An atomic, same-volume exchange. On a failed launch the old process
    /// still owns the menu and can reverse the same exchange.
    static func exchange(_ installed: URL, _ candidate: URL) throws {
        guard installed.deletingLastPathComponent() != candidate.deletingLastPathComponent(),
            FileSwap.exchange(installed.path, candidate.path)
        else { throw Failure.file }
    }
}

private struct BundleInfo: Decodable {
    let identifier, executable, build, shortVersion, updateKey, minimumSystem: String

    enum CodingKeys: String, CodingKey {
        case identifier = "CFBundleIdentifier"
        case executable = "CFBundleExecutable"
        case build = "CFBundleVersion"
        case shortVersion = "CFBundleShortVersionString"
        case updateKey = "LidwardUpdateKey"
        case minimumSystem = "LSMinimumSystemVersion"
    }
}

extension OperatingSystemVersion {
    fileprivate init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({ Int($0).map { $0 >= 0 } == true }) else { return nil }
        let numbers = parts.compactMap { Int($0) } + [0, 0]
        self.init(majorVersion: numbers[0], minorVersion: numbers[1], patchVersion: numbers[2])
    }
}

extension AppUpdate {
    static func prepare(
        release: Release, installed: URL, current: String, key: String, github: GitHub,
        status: () -> LidwardCLI.Result = {
            LidwardCLI.exec(LidwardCLI.newest, ["status", "--json"], timeout: 5)
        }
    ) throws -> URL? {
        guard try release.available(after: current) else { throw Failure.format }
        guard liveAllowsReplacement(status()) else { return nil }
        try validate(installed, version: current, key: key)
        let folder = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask,
            appropriateFor: installed, create: true)
        var ready = false
        defer {
            // Only an unused download is left here.
            if !ready { try? FileManager.default.removeItem(at: folder) }
        }
        try github.download(release, into: folder)
        let app = try unpack(in: folder, release: release, current: current, key: key)
        ready = liveAllowsReplacement(status())
        return ready ? app : nil
    }

    /// Only a completed rollback permits an explicit retry. A rejected
    /// signature, an interrupted exchange or an old unclassified block does not.
    static func block(_ version: String?) {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "rolledBackUpdate")
        defaults.set(version, forKey: "blockedUpdate")
    }

    /// The previous bundle stays available until the new process reports ready.
    @MainActor
    static func replace(
        installed: URL, candidate: URL, version: String,
        launch: () async throws -> Void
    ) async throws {
        try exchange(installed, candidate)
        // Block repeat launches only once the new app is actually in place.
        // An interrupted download or failed swap can be retried safely.
        block(version)
        do {
            try await launch()
            block(nil)
        } catch {
            do { try exchange(installed, candidate) } catch { throw Failure.restore }
            UserDefaults.standard.set(version, forKey: "rolledBackUpdate")
            throw Failure.launch
        }
    }
}
