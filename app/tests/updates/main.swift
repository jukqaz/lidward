import CryptoKit
import Foundation

// Temporary keys, a local fixture app, and a stub transport. Never opens a
// connection, the login keychain, or an installed Lidward.
typealias Update = AppUpdate
typealias Release = Update.Release
let fm = FileManager.default
if CommandLine.arguments.dropFirst() == ["--version"] {
    let info = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Info.plist")
    let data = try Data(contentsOf: info)
    let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
    print("lidward " + (dict["TestServiceVersion"] as! String))
    exit(0)
}
var failures = 0
func check(_ condition: Bool, _ name: String) {
    print("\(condition ? "PASS" : "FAIL")  \(name)")
    if !condition { failures += 1 }
}
func rejects(_ name: String, _ block: () throws -> Void) {
    do {
        try block()
        check(false, name)
    } catch { check(true, name) }
}

func release(_ tag: String, bytes: Int = 100, preview: Bool = false, draft: Bool = false) -> Release {
    Release(
        tagName: tag, draft: draft, prerelease: preview,
        assets: [
            .init(name: Update.archive, size: bytes), .init(name: Update.signature, size: 88),
        ])
}
check(try release("v0.10.1").available(after: "0.9.99"), "semantic version order")
check(try !release("0.4.0").available(after: "0.4.0"), "skip same version")
check(try !release("0.3.4").available(after: "0.4.0"), "no downgrade")

// A fresh status file can still predate a lid or power event during the download.
let onAC = #"{"power":"AC","lid_closed":false,"sleep_disabled":true}"#
func status(_ live: String, daemon: String = onAC, running: Bool = true, ok: Bool = true) -> LidwardCLI.Result {
    .init(
        ok: ok,
        output: """
            {"running":\(running),"daemon":\(daemon),"live":\(live)}
            """)
}
func swapAllowed(_ live: String, daemon: String = onAC, running: Bool = true, ok: Bool = true) -> Bool {
    Update.liveAllowsReplacement(status(live, daemon: daemon, running: running, ok: ok))
}
check(swapAllowed(onAC), "allow a matching open Mac on AC")
let released = onAC.replacingOccurrences(of: "true", with: "false")
check(swapAllowed(released, daemon: released), "manual off is safe when the flag is released")
check(!swapAllowed(onAC.replacingOccurrences(of: "false", with: "true")), "lid closed during download")
check(!swapAllowed(onAC.replacingOccurrences(of: "AC", with: "battery")), "adapter removed during download")
check(!swapAllowed(released), "lost hold during download")
check(!swapAllowed(onAC, daemon: released), "another tool acquired the flag during download")
check(!swapAllowed(onAC, running: false) && !swapAllowed(onAC, ok: false), "offline or failed status")
check(!swapAllowed("null") && !swapAllowed("{}") && !swapAllowed("false"), "missing live readings")
check(!swapAllowed(onAC.replacingOccurrences(of: "false", with: "0")), "reject invalid live booleans")
check(!swapAllowed(onAC.replacingOccurrences(of: "AC", with: "unknown")), "power source not known")
var late = status(onAC)
late.timedOut = true
check(!Update.liveAllowsReplacement(late), "ignore late output from a timed-out status check")
for tag in ["-f", "v1.0", "v1.2.3-beta.1", "v3.0.0+local", "01.2.0", "v1..2", ".1.2.3", "1.-1.1"] {
    rejects("invalid release tag \(tag)") { _ = try release(tag).available(after: "0.4.0") }
}
for r in [
    release("1.0.0", bytes: 0), release("1.0.0", bytes: Update.maxBytes + 1),
    release("1.0.0", preview: true), release("1.0.0", draft: true),
    Release(tagName: "1.0.0", draft: false, prerelease: false, assets: []),
] {
    rejects("ineligible release or invalid attachments") { _ = try r.available(after: "0.4.0") }
}
func answer(_ status: Int, _ body: String = "") -> Update.GitHub {
    .init { _, _ in .init(status: status, body: Data(body.utf8)) }
}
func fails(_ expected: Update.Failure, _ name: String, _ block: () throws -> Void) {
    do {
        try block()
        check(false, name)
    } catch { check(error as? Update.Failure == expected, name) }
}
var asked: [URL] = []
let published = Update.GitHub { url, _ in
    asked.append(url)
    let body = #"{"tag_name":"v0.5.0","draft":false,"prerelease":false,"assets":[]}"#
    return .init(status: 200, body: Data(body.utf8))
}
check(try published.latest()?.version == "0.5.0", "read the latest public release")
check(
    asked.map(\.absoluteString) == ["https://api.github.com/repos/jukqaz/lidward/releases/latest"],
    "one request to the public repository, with no account lookup")
check(try answer(404).latest() == nil, "public repository with no releases")
for code in [0, 301, 401, 403, 429, 500] {
    fails(.network, "HTTP \(code) is retried later, not treated as up to date") { _ = try answer(code).latest() }
}
fails(.format, "a sign-in page or damaged reply") { _ = try answer(200, "<html>").latest() }

let root = fm.temporaryDirectory.appendingPathComponent("lidward-update-test-" + UUID().uuidString)
try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
let key = Curve25519.Signing.PrivateKey()
let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
func fixture(
    _ folder: String, version: String, minimum: String = "14.0", serviceVersion: String? = nil,
    plist: [String: Any] = [:]
) throws -> URL {
    let url = root.appendingPathComponent(folder + "/Lidward.app")
    let contents = url.appendingPathComponent("Contents")
    let bin = contents.appendingPathComponent("MacOS")
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    let base: [String: Any] = [
        "CFBundleExecutable": "Lidward", "CFBundleIdentifier": Update.bundleID, "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": version, "CFBundleVersion": version,
        "LSMinimumSystemVersion": minimum, "TestServiceVersion": serviceVersion ?? version, Update.keyName: publicKey,
    ]
    let info = base.merging(plist) { $1 }
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    for name in ["Lidward", "lidward-cli"] {
        try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: bin.appendingPathComponent(name))
    }
    let cli = bin.appendingPathComponent("lidward-cli")
    guard
        LidwardCLI.exec(
            "/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "io.github.jukqaz.lidward", cli.path]
        ).ok,
        LidwardCLI.exec("/usr/bin/codesign", ["--force", "--sign", "-", url.path]).ok
    else { fatalError("sign test bundle") }
    return url
}

let old = try fixture("installed", version: "0.4.0")
let next = try fixture("release", version: "0.5.0")
let incompatible = try fixture("incompatible", version: "0.6.0", minimum: "999.0")
let mixed = try fixture("mixed", version: "0.5.0", serviceVersion: "0.4.0")
rejects("mismatched bundled service") { try Update.validate(mixed, version: "0.5.0", key: publicKey) }
rejects("incompatible macOS") { try Update.validate(incompatible, version: "0.6.0", key: publicKey) }
rejects("mismatched release version") { try Update.validate(next, version: "0.5.1", key: publicKey) }
rejects("changed trust root") { try Update.validate(next, version: "0.5.0", key: "other") }
let foreign = try fixture("foreign", version: "0.5.0", plist: ["CFBundleIdentifier": "com.example.other"])
rejects("foreign bundle identifier") { try Update.validate(foreign, version: "0.5.0", key: publicKey) }
let numeric = try fixture("numeric", version: "0.5.0", plist: ["CFBundleVersion": 5])
rejects("non-string bundle version") { try Update.validate(numeric, version: "0.5.0", key: publicKey) }
let incoming = root.appendingPathComponent("incoming")
try fm.createDirectory(at: incoming, withIntermediateDirectories: false)
let archive = incoming.appendingPathComponent(Update.archive)
let signature = incoming.appendingPathComponent(Update.signature)
guard LidwardCLI.exec("/usr/bin/ditto", ["-c", "-k", "--keepParent", next.path, archive.path]).ok else {
    fatalError("zip")
}
let zip = try Data(contentsOf: archive)
let r = release("v0.5.0", bytes: zip.count)
func unpack() throws -> URL { try Update.unpack(in: incoming, release: r, current: "0.4.0", key: publicKey) }
try Curve25519.Signing.PrivateKey().signature(for: zip).base64EncodedData().write(to: signature)
rejects("untrusted signature") { _ = try unpack() }
try key.signature(for: zip).base64EncodedData().write(to: signature)
var altered = zip
altered[0] ^= 1
try altered.write(to: archive)
rejects("tampered archive") { _ = try unpack() }
check(!fm.fileExists(atPath: incoming.appendingPathComponent("Lidward.app").path), "reject before extraction")
try zip.write(to: archive)
var downloads = 0
var served: [String: Data] = [:]
for file in [archive, signature] { served[file.lastPathComponent] = try Data(contentsOf: file) }
let source = Update.GitHub { url, limit in
    let base = "https://github.com/jukqaz/lidward/releases/download/v0.5.0/"
    guard url.absoluteString.hasPrefix(base), let body = served[url.lastPathComponent], body.count <= limit else {
        return .init(status: 404)
    }
    if url.lastPathComponent == Update.archive { downloads += 1 }
    return .init(status: 200, body: body)
}
/// Staging folders this process still has on disk.
let probe = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: old, create: true)
let stagingRoot = probe.deletingLastPathComponent()
try fm.removeItem(at: probe)
func staged() throws -> Set<String> {
    let mine = "NSIRD_" + ProcessInfo.processInfo.processName
    return Set(try fm.contentsOfDirectory(atPath: stagingRoot.path).filter { $0.hasPrefix(mine) })
}
let stagedBefore = try staged()
func prepare(_ readings: String...) throws -> URL? {
    var queue = readings
    let app = try Update.prepare(release: r, installed: old, current: "0.4.0", key: publicKey, github: source) {
        status(queue.removeFirst())
    }
    check(queue.isEmpty, "used the expected status readings")
    return app
}
let closed = onAC.replacingOccurrences(of: "false", with: "true")
check(swapAllowed(closed, daemon: closed), "matching closed lid and active hold on AC")
let sleeping = #"{"power":"AC","lid_closed":true,"sleep_disabled":false}"#
check(!swapAllowed(sleeping, daemon: sleeping), "closed without a confirmed hold")
check(try prepare(closed) == nil && downloads == 0, "skip download while live state disagrees")
check(try prepare(onAC, closed) == nil && downloads == 1, "defer a verified update if the lid just closed")
check(try staged() == stagedBefore, "discard staged files after deferral")
try Update.validate(old, version: "0.4.0", key: publicKey)
check(try prepare(closed) == nil && downloads == 1, "no repeated download while deferred")
guard let candidate = try prepare(onAC, onAC) else { fatalError("should resume when ready") }
check(downloads == 2, "download resumes once after recovery")
check(try staged().subtracting(stagedBefore).count == 1, "only the verified update stays staged")
check(candidate.deletingLastPathComponent() != incoming, "download and verify in an isolated replacement directory")
try Update.exchange(old, candidate)
try Update.validate(old, version: "0.5.0", key: publicKey)
try Update.validate(candidate, version: "0.4.0", key: publicKey)
let alias = root.appendingPathComponent("alias.app")
try fm.createSymbolicLink(at: alias, withDestinationURL: candidate)
rejects("an app path cannot redirect to a different bundle") {
    try Update.validate(alias, version: "0.4.0", key: publicKey)
}
check(true, "verified package and atomic replacement")
try Update.exchange(old, candidate)
try Update.validate(old, version: "0.4.0", key: publicKey)
check(true, "atomic rollback")
try Data("unexpected".utf8).write(to: candidate.appendingPathComponent("Contents/MacOS/Lidward"))
rejects("tampered app seal") { try Update.validate(candidate, version: "0.5.0", key: publicKey) }
// Finder keeps a custom icon and a colour tag in the bundle's own attributes.
let finderInfo = "0000000000000000000C00000000000000000000000000000000000000000000"
guard LidwardCLI.exec("/usr/bin/xattr", ["-wx", "com.apple.FinderInfo", finderInfo, old.path]).ok else {
    fatalError("tag")
}
fails(.installed, "a tag on the installed app isn't the release's fault") { _ = try prepare(onAC) }
check(downloads == 2, "and nothing is downloaded for it")
// Only the directories created by this test and its stub download belong to the fixture.
let staging = candidate.deletingLastPathComponent()
guard try staged().subtracting(stagedBefore) == [staging.lastPathComponent] else {
    fatalError("unexpected staging directory")
}
try fm.removeItem(at: staging)
try fm.removeItem(at: root)
exit(failures == 0 ? 0 : 1)
