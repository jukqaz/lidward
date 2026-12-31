import Foundation

struct LogDoor {
    static let address = (Bundle.main.object(forInfoDictionaryKey: "LidwardLogURL") as? String).flatMap(URL.init)

    let url: URL
    var session = URLSession(
        configuration: {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 20
            config.httpShouldSetCookies = false
            config.urlCredentialStorage = nil
            config.httpAdditionalHeaders = ["User-Agent": "Lidward"]
            return config
        }())

    enum Answer { case done, refused, later }

    func send(_ reports: [Report]) async -> Answer {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(reports.map { $0.line + "\n" }.joined().utf8)
        return await ask(request)
    }

    func forget(_ id: String) async -> Answer {
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue(id, forHTTPHeaderField: "Logs-ID")
        return await ask(request)
    }

    private func ask(_ request: URLRequest) async -> Answer {
        guard let answer = try? await session.data(for: request).1 as? HTTPURLResponse else { return .later }
        return switch answer.statusCode {
        case 200..<300: .done
        case 400, 413: .refused
        default: .later
        }
    }
}
