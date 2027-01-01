import Foundation
import Synchronization

let appVersion = "0.19.0"
var failed = 0
func check(_ name: String, _ ok: Bool, _ seen: Any = "") {
    if !ok { failed += 1 }
    print("\(ok ? "PASS" : "FAIL")  \(name)\(ok ? "" : "  \(seen)")")
}

final class Door: URLProtocol {
    struct Asked {
        let method: String
        let id: String?
        let body: Data
        var lines: [[String: Any]] {
            body.split(separator: 10).compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
    }
    private static let state = Mutex((status: 200, asked: [Asked]()))

    static func answer(_ status: Int) { state.withLock { $0.status = status } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var part = [UInt8](repeating: 0, count: 65536)
            while case let count = stream.read(&part, maxLength: part.count), count > 0 { body += part[..<count] }
        }
        let asked = Asked(
            method: request.httpMethod ?? "", id: request.value(forHTTPHeaderField: "Logs-ID"), body: body)
        let status = Self.state.withLock {
            $0.asked.append(asked)
            return $0.status
        }
        let answer = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    static func take() -> [Asked] {
        state.withLock { state in
            defer { state.asked = [] }
            return state.asked
        }
    }
}

let config = URLSessionConfiguration.ephemeral
config.protocolClasses = [Door.self]
let door = LogDoor(url: URL(string: "https://door.invalid/v1/logs")!, session: URLSession(configuration: config))
let folder = FileManager.default.temporaryDirectory.appending(path: "lidward-share-\(getpid())").path
let store = UserDefaults(suiteName: folder)!
let preferences = Preferences(store)
let start = Date(timeIntervalSince1970: 1_798_700_000)

func line(_ event: String, _ seconds: Double, _ more: [String: Any] = [:]) -> String {
    let stamp = (start + seconds).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    let all = more.merging(["timestamp": stamp, "event": event, "level": "WARN"]) { $1 }
    return String(decoding: try! JSONSerialization.data(withJSONObject: all), as: UTF8.self)
}
func report(_ text: String, id: String? = "1") -> Report? {
    Report(text, id: id, version: appVersion, macOS: "macOS 27.1")
}
func fields(_ report: Report?) -> [String: Any] {
    report.flatMap { try? JSONSerialization.jsonObject(with: Data($0.line.utf8)) as? [String: Any] } ?? [:]
}

let sample = fields(
    report(
        line(
            "wifi", 0,
            [
                "by": "app", "pid": 42, "network": "Home", "pct": 40, "owned": true,
                "message": "can't open /Users/someone/My File.txt: denied, ask someone@example.com",
                "seen": ["lid": "closed", "displays": ["built-in 10x10 off", "external 20x20 on"]],
            ])))
check(
    "only known values are sent, without paths and addresses",
    sample["pid"] == nil && sample["network"] == nil && sample["pct"] as? Int == 40 && sample["owned"] as? Bool == true
        && sample["msg"] as? String == "can't open <path>: denied, ask ***" && sample["seen_lid"] as? String == "closed"
        && sample["seen_displays"] as? String == "built-in 10x10 off, external 20x20 on", sample)
check(
    "snapshots, unknown events and broken lines stay here",
    [line("snapshot", 0), line("typed", 0), "{}", ""].allSatisfy { report($0) == nil })
check("nothing but a crash goes without a number", report(line("wifi", 0), id: nil) == nil)
let crash = line("crash", 5, ["by": "macos", "frames": ["Lidward 11", "dyld 22 start"], "version": "0.18.1"])
let crashed = fields(report(crash))
check(
    "a crash has its version and place, and no number",
    crashed["id"] == nil && crashed["ver"] as? String == "0.18.1" && crashed["part"] as? String == "crash"
        && crashed["frames"] as? String == "Lidward 11\ndyld 22 start", crashed)
check(
    "the same line has the same mark, another line another",
    report(crash)?.line == report(crash)?.line
        && fields(report(line("wifi", 1)))["run"] as? String != fields(report(line("wifi", 2)))["run"] as? String)
let bare = fields(report(line("crash", 6, ["by": "macos", "version": ""])))
check("a crash of the service, which has no version, isn't refused", bare["ver"] as? String == "unknown", bare)
check(
    "what the service decides is sent",
    ["power", "holding", "released", "sleep", "battery_low", "thermal", "closed_limit", "guard_release"]
        .allSatisfy { report(line($0, 0)) != nil })
let paths = [
    "/Users/kim/John's Stuff/a, b.txt": "<path>", "no /Applications/Other App.app/x: denied": "no <path>: denied",
    "~/a@b.c/x\nnext": "<path>\nnext", "1/2 of a/b": "1/2 of a/b",
]
check("whole paths are hidden", paths.allSatisfy { Report.hide($0) == $1 }, paths.keys.map(Report.hide))
let long = (0..<900).compactMap { report(line("io", Double($0), ["message": String(repeating: "x", count: 300)])) }
let batches = Report.batches(long)
check(
    "a long log goes in small parts that miss nothing",
    batches.count > 2 && batches.flatMap { $0 } == long && Report.batches([]).isEmpty
        && batches.allSatisfy { $0.count <= 400 && $0.map(\.line.utf8.count).reduce($0.count, +) <= Report.size })
let twins = (0..<900).compactMap { report(line("io", Double($0 / 3), ["message": "\($0)"])) }
let parts = Report.batches(twins)
check(
    "lines of the same moment stay together, as only their time is remembered",
    parts.count > 2 && parts.flatMap { $0 } == twins
        && zip(parts, parts.dropFirst()).allSatisfy { $0.last?.date != $1.first?.date }, parts.map(\.count))

var log = [line("wifi", 1), line("network", 2)]
var crashes: [String] = []
@MainActor func work() async -> [Door.Asked] {
    let (crashes, made) = (crashes, log.compactMap { report($0, id: preferences.shareID) })
    await LogSharer.work(
        door, preferences, crashes: { _ in crashes }, logs: { _, since in made.filter { $0.date > since } })
    return Door.take()
}
func events(_ asked: [Door.Asked]) -> [String] {
    asked.flatMap { $0.lines.map { $0["event"] as? String ?? "" } }
}

preferences.crashesUntil = start
var asked = await work()
check("nothing is sent before the user agrees", asked.isEmpty, asked)
crashes = [crash]
asked = await work()
check("except a crash, once", events(asked) == ["crash"] && asked[0].lines[0]["id"] == nil, asked)
asked = await work()
check("and not again", asked.isEmpty, asked)

preferences.shareID = "first"
Door.answer(503)
asked = await work()
check("a refused day is kept", events(asked) == ["wifi", "network"] && preferences.sharedUntil == nil, asked)
Door.answer(200)
asked = await work()
check(
    "and sent later with the number",
    events(asked) == ["wifi", "network"] && asked[0].lines[0]["id"] as? String == "first", asked)
log.append(line("io", 3))
asked = await work()
check("nothing more on the same day", asked.isEmpty, asked)
preferences.sharedAt = Date(timeIntervalSinceNow: -90_000)
asked = await work()
check("only what is new the next day", events(asked) == ["io"], asked)

(preferences.shareID, preferences.forgetting) = (nil, ["first"])
Door.answer(503)
_ = await work()
check("an unanswered deletion is asked again", preferences.forgetting == ["first"])
Door.answer(204)
asked = await work()
check("turning it off deletes what was sent", asked.count == 1 && asked[0].method == "DELETE" && asked[0].id == "first")
asked = await work()
check("and that ends it", asked.isEmpty && preferences.forgetting.isEmpty, asked)

store.removePersistentDomain(forName: folder)
try? FileManager.default.removeItem(atPath: folder + ".plist")
exit(failed == 0 ? 0 : 1)
