#if canImport(Darwin)
import Foundation
import Network

final class AppleLoopbackListener: LoopbackListening {
    let callbacks: AsyncThrowingStream<[String: String], any Error>
    private let listener: NWListener

    init(port: UInt16, onReady: @escaping @Sendable () -> Void,
         answer: @escaping @Sendable (Data?) -> (response: Data, callback: [String: String]?)) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        let (callbacks, continuation) = AsyncThrowingStream.makeStream(of: [String: String].self)
        self.callbacks = callbacks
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
                let (response, callback) = answer(data)
                connection.send(content: response, completion: .contentProcessed { _ in
                    connection.cancel()
                    if let callback { continuation.yield(callback) }
                })
            }
        }
        listener.start(queue: queue)
    }

    func stop() { listener.cancel() }
}
#endif
