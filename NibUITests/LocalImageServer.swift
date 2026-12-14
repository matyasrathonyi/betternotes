import Foundation
import Network

/// A tiny HTTP server in the test runner, on the simulator's loopback: every GET gets the same PNG. The app under test
/// reaches it at `http://127.0.0.1:<port>/...`, so a web image can load without the internet. Counts the requests.
final class LocalImageServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalImageServer")
    private let body: Data
    private let lock = NSLock()
    private var count = 0
    private(set) var port: UInt16 = 0

    var requests: Int { lock.withLock { count } }

    init(png: Data) throws {
        body = png
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] c in self?.serve(c) }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 10)
        guard let p = listener.port?.rawValue, p != 0 else {
            listener.cancel()
            throw URLError(.cannotConnectToHost)
        }
        port = p
    }

    func stop() { listener.cancel() }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, data != nil else { c.cancel(); return }
            self.lock.withLock { self.count += 1 }
            var head = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(self.body.count)\r\n"
            head += "Connection: close\r\n\r\n"
            c.send(content: Data(head.utf8) + self.body, completion: .contentProcessed { _ in c.cancel() })
        }
    }
}
