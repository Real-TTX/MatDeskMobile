import CoreVideo
import Network
import XCTest
@testable import DeskHost

/// Waits until `done`, looking every ten milliseconds.
func until(_ what: String, seconds: Double = 10, _ done: () -> Bool) async throws {
    let end = Date().addingTimeInterval(seconds)
    while !done() {
        if Date() > end { throw NSError(domain: "DeskHostTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "no \(what) within \(seconds) s"]) }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}

/// A picture of the screen as ReplayKit gives it, in a random grey.
func picture(_ width: Int, _ height: Int) throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attributes, &buffer)
    let made = try XCTUnwrap(buffer)
    CVPixelBufferLockBaseAddress(made, [])
    for plane in 0..<2 {
        let bytes = CVPixelBufferGetBytesPerRowOfPlane(made, plane) * CVPixelBufferGetHeightOfPlane(made, plane)
        memset(CVPixelBufferGetBaseAddressOfPlane(made, plane), Int32.random(in: 60...180), bytes)
    }
    CVPixelBufferUnlockBaseAddress(made, [])
    return made
}

/// Listens for WebSockets on a free port of this machine.
func webSocketListener(answersPings: Bool = true) throws -> NWListener {
    let options = NWProtocolWebSocket.Options()
    options.autoReplyPing = answersPings
    let parameters = NWParameters.tcp
    parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
    return try NWListener(using: parameters, on: .any)
}

extension NWListener {
    /// Starts it (`newConnectionHandler` is set) and says its port.
    func startedPort(on queue: DispatchQueue) async throws -> UInt16 {
        let ready = AsyncStreamBox<Bool>()
        stateUpdateHandler = { state in
            if case .ready = state { ready.yield(true) }
            if case .failed = state { ready.yield(false) }
        }
        start(queue: queue)
        guard await ready.next() == true, let port = port?.rawValue else { throw HostSocketError.closed }
        return port
    }
}

/// A small web server on this machine: every request gets what the test says and closes its connection. It does not know https: whoever begins with that is turned away.
final class WebServer: @unchecked Sendable {
    typealias Answer = @Sendable (String) -> (status: Int, body: String)

    private let listener: NWListener
    private let queue = DispatchQueue(label: "test-web-server")
    private let lock = NSLock()
    private let answer: Answer
    private var seen: [String] = []

    /// `answer`: to "GET /path" or "POST /path".
    init(_ answer: @escaping Answer) throws {
        self.answer = answer
        listener = try NWListener(using: .tcp, on: .any)
    }

    /// What it was asked, in this order.
    var requests: [String] { lock.withLock { seen } }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.read(connection, Data())
        }
        return URL(string: "http://127.0.0.1:\(try await listener.startedPort(on: queue))")!
    }

    func stop() { listener.cancel() }

    private func read(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            guard let self, let data else { connection.cancel(); return }
            let all = before + data
            // what TLS begins with (a handshake record)
            let isSecure = all.first == 0x16
            guard let request = isSecure ? "" : WebServer.request(all) else { self.read(connection, all); return }
            if !isSecure { self.lock.withLock { self.seen.append(request) } }
            let (status, body) = isSecure ? (400, "") : self.answer(request)
            let head = "HTTP/1.1 \(status) Test\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data((head + body).utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    /// Method and path, once the whole request is there.
    private static func request(_ data: Data) -> String? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let length = lines.first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
        guard data.endIndex - end.upperBound >= length else { return nil }
        return lines[0].components(separatedBy: " ").prefix(2).joined(separator: " ")
    }
}

extension NWConnection {
    /// One frame of the desk wire.
    func say(_ frame: AgentFrame) {
        let context = ContentContext(identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
        send(content: AgentWire.encode(frame), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }
}
