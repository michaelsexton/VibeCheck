import Foundation

/// Receives the browser redirect at the end of a web sign-in. Listens on this computer only.
public enum LoopbackServer {
    public static let port: UInt16 = 43117
    public static var baseURL: String { "http://localhost:\(port)" }

    /// Waits for a request to `path`, calling `onReady` once it is safe to open the browser.
    public static func waitForCallback(path: String, timeout: Duration = .seconds(300),
                                       onReady: @escaping @Sendable () -> Void) async throws -> [String: String] {
        let listener = try LoopbackListener(port: port, onReady: onReady) { answer($0, path: path) }
        defer { listener.stop() }

        return try await withThrowingTaskGroup(of: [String: String].self) { group in
            group.addTask {
                for try await callback in listener.callbacks { return callback }
                throw CancellationError()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw ServiceError("Sign-in timed out")
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    /// The page to show for a request, and the values it came with if it's the one for `path`.
    private static func answer(_ request: Data?, path: String) -> (response: Data, callback: [String: String]?) {
        let line = request.flatMap { String(data: $0, encoding: .utf8) }?.components(separatedBy: "\r\n").first ?? ""
        let target = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let components = URLComponents(string: target)
        let matches = line.hasPrefix("GET ") && components?.path == path
        let text = matches ? "All set. You can close this tab and return to VibeCheck." : "Not found."
        let body = "<!doctype html><meta charset=utf-8><title>VibeCheck</title><body style='font:17px -apple-system;text-align:center;margin-top:20vh'>\(text)"
        let response = "HTTP/1.1 \(matches ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        let values = (components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        return (Data(response.utf8), matches ? Dictionary(values, uniquingKeysWith: { first, _ in first }) : nil)
    }

    static func randomToken() -> String {
        Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64URL
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
