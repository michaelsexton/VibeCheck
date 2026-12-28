import Foundation

public struct ServiceError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// JSON client that spaces out requests and retries when a service says it is busy.
actor HTTPClient {
    private let interval: TimeInterval
    private var nextSlot = Date.distantPast
    private let session: URLSession

    init(minimumInterval: TimeInterval) {
        interval = minimumInterval
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = ["User-Agent": "MusicLibraryApp/0.1", "Accept": "application/json"]
        session = URLSession(configuration: config)
    }

    /// Returns the body and status of any response other than "busy", which is retried.
    func data(for request: URLRequest) async throws -> (Data, Int) {
        for attempt in 0... {
            let slot = max(Date(), nextSlot)
            nextSlot = slot.addingTimeInterval(interval)
            let wait = slot.timeIntervalSinceNow
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }

            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            guard status == 503 || status == 429 else { return (data, status) }
            // MusicBrainz sheds load by refusing most searches and asking for a retry in a second,
            // so follow its delay when given; back off only when it isn't.
            guard attempt < 9 else { break }
            let requested = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            try await Task.sleep(for: .seconds(min(8, requested ?? pow(2, Double(attempt)))))
        }
        throw ServiceError("The service is busy. Try again in a moment.")
    }

    func json<T: Decodable & Sendable>(_ type: T.Type, _ request: URLRequest) async throws -> T {
        let (data, status) = try await data(for: request)
        guard (200..<300).contains(status) else { throw ServiceError("Request failed (HTTP \(status))") }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw ServiceError("Unexpected response from \(request.url?.host() ?? "service")") }
    }
}

extension URL {
    /// Builds a URL with strictly encoded query values ("+" and "&" in artist names matter).
    static func build(_ base: String, _ query: [String: String]) -> URL {
        URL(string: query.isEmpty ? base : base + "?" + formEncode(query))!
    }

    static func formEncode(_ values: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return values.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed)!)" }
            .joined(separator: "&")
    }
}

extension URLRequest {
    static func form(_ url: String, _ values: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(URL.formEncode(values).utf8)
        return request
    }
}
