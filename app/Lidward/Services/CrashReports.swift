import Foundation

enum CrashReports {
    private struct Header: Decodable {
        let timestamp: String
        let bugType: String
        let appVersion: String?
        let osVersion: String?
    }
    private struct Report: Decodable {
        struct Exception: Decodable { let type, signal: String? }
        struct Frame: Decodable {
            let imageIndex, imageOffset: Int
            let symbol: String?
        }
        struct Thread: Decodable { let frames: [Frame]? }
        struct Image: Decodable { let name, path: String? }

        let procName: String
        let codeSigningID: String?
        let exception: Exception?
        let asi: [String: [String]]?
        let faultingThread: Int?
        let threads: [Thread]?
        let usedImages: [Image]?
    }

    static func read(since: Date) -> [String] {
        [NSHomeDirectory(), ""].flatMap { root in
            let folder = root + "/Library/Logs/DiagnosticReports"
            let names = FileManager.default.enumerator(atPath: folder)?.compactMap { $0 as? String } ?? []
            return names.filter { $0.hasSuffix(".ips") && $0.localizedCaseInsensitiveContains("lidward") }
                .compactMap { try? String(contentsOfFile: folder + "/" + $0, encoding: .utf8) }
                .compactMap { line($0, since: since) }
        }
    }

    static func line(_ text: String, since: Date) -> String? {
        let parts = text.split(separator: "\n", maxSplits: 1)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard parts.count == 2,
            let header = try? decoder.decode(Header.self, from: Data(parts[0].utf8)), header.bugType == "309",
            let report = try? decoder.decode(Report.self, from: Data(parts[1].utf8)),
            report.codeSigningID?.hasPrefix("io.github.jukqaz.lidward") == true,
            let time = header.timestamp.wholeMatch(of: #/([-0-9]{10}) ([:0-9]{8})(?:\.\d+)? ([-+]\d\d)(\d\d)/#)
        else { return nil }
        let stamp = "\(time.1)T\(time.2).000\(time.3):\(time.4)"
        guard let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(stamp), date >= since
        else { return nil }

        let cause = [report.exception?.type, report.exception?.signal].compactMap { $0 }.joined(separator: " ")
        let said = (report.asi ?? [:]).sorted { $0.key < $1.key }.flatMap(\.value)
        let threads = report.threads ?? []
        let thread = report.faultingThread.flatMap { threads.indices.contains($0) ? threads[$0] : nil }
        let frames = (thread?.frames ?? []).prefix(24).map { frame in
            let images = report.usedImages ?? []
            let image = images.indices.contains(frame.imageIndex) ? images[frame.imageIndex] : nil
            let ours = image?.name?.lowercased().hasPrefix("lidward") == true
            let known = ours || ["/System/", "/usr/lib/"].contains { image?.path?.hasPrefix($0) == true }
            return "\(known ? image?.name ?? "?" : "?") \(frame.imageOffset) \(known ? frame.symbol ?? "" : "")"
                .trimmingCharacters(in: .whitespaces)
        }
        let fields: [String: Any] = [
            "timestamp": stamp, "by": "macos", "event": "crash", "level": "ERROR", "process": report.procName,
            "version": header.appVersion ?? "", "macos": header.osVersion ?? "", "frames": Array(frames),
            "message": ([cause] + said).filter { !$0.isEmpty }.joined(separator: ": ")
                .replacing(NSHomeDirectory(), with: "~"),
        ]
        return (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) }
    }
}
