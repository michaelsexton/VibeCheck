import Foundation
import Network

/// Receives the browser redirect at the end of a web sign-in. Listens on this Mac only.
public enum LoopbackServer {
    public static let port: UInt16 = 43117
    public static var baseURL: String { "http://localhost:\(port)" }

    /// Waits for a request to `path`, calling `onReady` once it is safe to open the browser.
    public static func waitForCallback(path: String, timeout: Duration = .seconds(300),
                                       onReady: @escaping @Sendable () -> Void) async throws -> [String: String] {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        let (callbacks, continuation) = AsyncThrowingStream.makeStream(of: [String: String].self)
        let queue = DispatchQueue(label: "sign-in-callback")

        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: onReady()
            case .failed(let error):
                continuation.finish(throwing: ServiceError("Could not listen for the sign-in callback: \(error.localizedDescription)"))
            default: break
            }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let line = data.flatMap { String(data: $0, encoding: .utf8) }?.components(separatedBy: "\r\n").first ?? ""
                let target = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let components = URLComponents(string: target)
                let matches = line.hasPrefix("GET ") && components?.path == path
                let text = matches ? "All set. You can close this tab and return to Music Library." : "Not found."
                let body = "<!doctype html><meta charset=utf-8><title>Music Library</title><body style='font:17px -apple-system;text-align:center;margin-top:20vh'>\(text)"
                let response = "HTTP/1.1 \(matches ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                    guard matches else { return }
                    continuation.yield(Dictionary((components?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                                                  uniquingKeysWith: { first, _ in first }))
                })
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel() }

        return try await withThrowingTaskGroup(of: [String: String].self) { group in
            group.addTask {
                for try await callback in callbacks { return callback }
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
