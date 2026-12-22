// Run explicitly on the release Mac. The menu bar app never reads the signing key.
import CryptoKit
import Foundation
import Security

typealias Key = Curve25519.Signing.PrivateKey
let fm = FileManager.default
let folder = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Lidward")
let publicFile = folder.appendingPathComponent("UpdateKey.pub")
let item: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrSynchronizable as String: false,
    kSecAttrService as String: "io.github.jukqaz.lidward.release",
    kSecAttrAccount as String: "Lidward release signing",
]

struct SigningError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

func signingKey(create: Bool) throws -> Key {
    var query = item
    query[kSecReturnData as String] = true
    var raw: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &raw)
    if status == errSecSuccess, let data = raw as? Data { return try Key(rawRepresentation: data) }
    guard status == errSecItemNotFound, create, !fm.fileExists(atPath: publicFile.path)
    else { throw SigningError("Signing key unavailable. Refusing to replace an existing key.") }
    let key = Key()
    var record = item
    record[kSecValueData as String] = key.rawRepresentation
    record[kSecAttrLabel as String] = "Lidward update signing"
    guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else { throw SigningError("Could not store key locally.") }
    return key
}

func run(_ tool: String, _ arguments: [String]) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = arguments
    try p.run()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw SigningError("Packaging failed.") }
}

func publicKey() throws -> Data {
    guard let data = try? Data(contentsOf: publicFile),
          let decoded = Data(base64Encoded: data), decoded.count == 32 else {
        throw SigningError("Missing or invalid release public key.")
    }
    return data
}

func initialize() throws {
    if fm.fileExists(atPath: publicFile.path) {
        _ = try publicKey()
        print("Public key already configured. Keychain was not queried.")
        return
    }
    let key = try signingKey(create: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try key.publicKey.rawRepresentation.base64EncodedData().write(to: publicFile, options: .withoutOverwriting)
    print("Local signing key ready. Rebuild the app to include the public key.")
}

func package(version: String) throws {
    // The wrapper enters the requesting checkout. Never embed its path in the signer.
    let build = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("app/build")
    let app = build.appendingPathComponent("Lidward.app")
    let publicData = try publicKey()
    try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
    guard let bundle = Bundle(url: app), bundle.bundleIdentifier == "io.github.jukqaz.lidward.app",
          bundle.object(forInfoDictionaryKey: "LidwardUpdateKey") as? String == String(data: publicData, encoding: .utf8),
          bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == version,
          bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
          let cli = bundle.url(forAuxiliaryExecutable: "lidward-cli") else {
        throw SigningError("Build the current release with this Mac's public key first.")
    }
    let p = Process(), pipe = Pipe()
    p.executableURL = cli
    p.arguments = ["--version"]
    p.standardOutput = pipe
    try p.run()
    p.waitUntilExit()
    guard p.terminationStatus == 0, let output = try pipe.fileHandleForReading.readToEnd(),
          String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "lidward \(version)"
    else { throw SigningError("Bundled CLI version mismatch.") }

    let releases = build.appendingPathComponent("releases")
    let destination = releases.appendingPathComponent(version)
    guard !fm.fileExists(atPath: destination.path) else { throw SigningError("Release already exists.") }
    let staging = releases.appendingPathComponent(".prepare-" + UUID().uuidString)
    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
    let archive = staging.appendingPathComponent("Lidward-macOS-arm64.zip")
    let signature = archive.appendingPathExtension("sig")
    defer {
        try? fm.removeItem(at: archive)
        try? fm.removeItem(at: signature)
        rmdir(staging.path)
    }
    try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, archive.path])
    let data = try Data(contentsOf: archive)
    guard data.count <= 16 * 1024 * 1024 else { throw SigningError("Archive exceeds the update size limit.") }

    // All local checks have passed. Read the private key once, only for signing.
    let key = try signingKey(create: false)
    guard key.publicKey.rawRepresentation.base64EncodedData() == publicData else {
        throw SigningError("Public key does not match.")
    }
    try key.signature(for: data).base64EncodedData().write(to: signature, options: .withoutOverwriting)
    try fm.moveItem(at: staging, to: destination)
    print("Prepared v\(version) locally in \(destination.path). No files were uploaded.")
}

do {
    let args = CommandLine.arguments
    if args.count == 2, args[1] == "init" {
        try initialize()
    } else if args.count == 3, args[1] == "package" {
        try package(version: args[2])
    } else {
        throw SigningError("Usage: sh app/tools/update-sign.sh init|package")
    }
} catch {
    let message = (error as? SigningError)?.message ?? "Could not prepare the release. Check local files and permissions."
    fputs("\(message)\n", stderr)
    exit(1)
}
