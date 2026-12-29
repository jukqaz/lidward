import CryptoKit
import Foundation

enum AppUpdate {
    static let repository = "jukqaz/lidward"
    static let archive = "Lidward-macOS-arm64.zip"
    static let signature = archive + ".sig"
    static let keyName = BundleInfo.CodingKeys.updateKey.rawValue
    static let bundleID = "io.github.jukqaz.lidward.app"
    static let maxBytes = 16 * 1024 * 1024

    enum Failure: Error {
        case network, format, incompatible, untrusted, installed, file, launch, restore
        var message: String {
            switch self {
            case .network:
                tr("Couldn’t reach GitHub. Try again later.", "GitHub에 연결하지 못했습니다. 잠시 후 다시 시도하세요.")
            case .format, .untrusted:
                tr("Not installed: the download couldn’t be verified.", "파일을 믿을 수 없어 설치하지 않았습니다.")
            case .incompatible:
                tr("This version can’t run on this Mac.", "이 Mac에서 쓸 수 없는 버전입니다.")
            case .installed:
                tr("Remove the app’s custom icon or tag, or download it again.", "앱에 붙인 아이콘이나 태그를 지우거나 앱을 다시 받으세요.")
            case .file:
                tr("Couldn’t install. Check free space and permissions.", "설치하지 못했습니다. 저장 공간과 쓰기 권한을 확인하세요.")
            case .launch:
                tr("The update failed, so the previous version was restored.", "설치하지 못해 이전 버전으로 되돌렸습니다.")
            case .restore:
                tr("Please reinstall Lidward.", "Lidward를 다시 설치하세요.")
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

    struct GitHub {
        struct Response {
            var status: Int
            var body = Data()
        }
        var get: (_ url: URL, _ limit: Int, _ received: @escaping (Int) -> Void) throws -> Response = {
            try Download.run($0, limit: $1, received: $2)
        }

        func latest() throws -> Release {
            guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
                throw Failure.format
            }
            let response = try get(url, 1024 * 1024) { _ in }
            guard response.status == 200 else { throw Failure.network }
            guard let release = try? JSONDecoder().decode(Release.self, from: response.body) else {
                throw Failure.format
            }
            return release
        }

        func download(_ release: Release, into directory: URL, percent: @escaping (Int) -> Void = { _ in }) throws {
            let size = release.assets.first { $0.name == archive }?.size ?? maxBytes
            var last = 0
            for (name, limit) in [(signature, 128), (archive, maxBytes)] {
                let path = "https://github.com/\(repository)/releases/download/\(release.tagName)/\(name)"
                guard let url = URL(string: path) else { throw Failure.format }
                let response = try get(url, limit) { received in
                    let now = min(100, received * 100 / size)
                    if name == archive, now > last {
                        last = now
                        percent(now)
                    }
                }
                guard response.status == 200 else { throw Failure.network }
                do {
                    try response.body.write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
                } catch { throw Failure.file }
            }
        }
    }

    private final class Download: NSObject, URLSessionDataDelegate {
        private let limit: Int
        private let received: (Int) -> Void
        private let done = DispatchSemaphore(value: 0)
        private var response = GitHub.Response(status: 0)
        private var failed = false

        private init(limit: Int, received: @escaping (Int) -> Void) { (self.limit, self.received) = (limit, received) }

        static func run(_ url: URL, limit: Int, received: @escaping (Int) -> Void) throws -> GitHub.Response {
            guard url.scheme == "https" else { throw Failure.network }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 120
            config.httpShouldSetCookies = false
            config.urlCredentialStorage = nil
            config.httpAdditionalHeaders = ["User-Agent": "Lidward"]
            let transfer = Download(limit: limit, received: received)
            let session = URLSession(configuration: config, delegate: transfer, delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            session.dataTask(with: url).resume()
            guard transfer.done.wait(timeout: .now() + 130) == .success, !transfer.failed else {
                throw Failure.network
            }
            return transfer.response
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(request.url?.scheme == "https" ? request : nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            if response.body.count + data.count > limit {
                failed = true
                dataTask.cancel()
            } else {
                response.body.append(data)
                received(response.body.count)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            response.status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            failed = failed || error != nil
            done.signal()
        }
    }
}

extension AppUpdate {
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
        guard result.ok,
            let report = try? decoder.decode(Report.self, from: Data(result.output.utf8))
        else { return false }
        let live = report.live
        return report.running && live.power == "AC" && live == report.daemon && (!live.lidClosed || live.sleepDisabled)
    }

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
        let service = LidwardCLI.exec(cli.path, ["--version"])
        guard service.ok, service.output == "lidward \(version)" else { throw Failure.format }
    }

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
        percent: @escaping (Int) -> Void = { _ in },
        status: () -> LidwardCLI.Result = {
            LidwardCLI.exec(LidwardCLI.newest, ["status", "--json"], timeout: 5)
        }
    ) throws -> URL? {
        guard liveAllowsReplacement(status()) else { return nil }
        func checkInstalled() throws {
            do { try validate(installed, version: current, key: key) } catch { throw Failure.installed }
        }
        try checkInstalled()
        let folder = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask,
            appropriateFor: installed, create: true)
        var ready = false
        defer {
            if !ready { try? FileManager.default.removeItem(at: folder) }
        }
        try github.download(release, into: folder, percent: percent)
        let app = try unpack(in: folder, release: release, current: current, key: key)
        try checkInstalled()
        ready = liveAllowsReplacement(status())
        return ready ? app : nil
    }

    static func block(_ version: String?) {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "rolledBackUpdate")
        defaults.set(version, forKey: "blockedUpdate")
    }

    @MainActor
    static func replace(
        installed: URL, candidate: URL, version: String,
        launch: () async throws -> Void
    ) async throws {
        try exchange(installed, candidate)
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
