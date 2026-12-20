import Foundation

public enum HostSocketError: Error, Equatable {
    /// 401 at the attach: the server forgot the token (the id ran out) - register again.
    case forgotten
    case closed
}

/// The attach socket of a host (GET /api/desk/attach, `Authorization: Bearer mdq_…`): one binary WebSocket message per AgentFrame. Sends are kept in order.
public final class HostSocket: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private let opened = AsyncStreamBox<Result<Void, Error>>()
    private let sendQueue = SerialSender()

    public override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// Opens the socket; throws `.forgotten` for a 401.
    public func connect(_ url: URL, token: String) async throws {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = AgentWire.maxMessageBytes + 1024
        self.task = task
        task.resume()
        switch await opened.next() {
        case .success: return
        case .failure(let error): throw error
        case nil: throw HostSocketError.closed
        }
    }

    public func send(_ frame: AgentFrame) async throws {
        guard let task else { throw HostSocketError.closed }
        let message = AgentWire.encode(frame)
        try await sendQueue.run { try await task.send(.data(message)) }
    }

    /// The next frame; nil when the socket closed.
    public func receive() async -> AgentFrame? {
        guard let task else { return nil }
        while true {
            guard let message = try? await task.receive() else { return nil }
            if case .data(let data) = message, let frame = try? AgentWire.decode(data) { return frame }
        }
    }

    /// A ping every 20 seconds keeps the way open (proxies drop a quiet socket); false when it was not answered.
    public func ping() async -> Bool {
        guard let task else { return false }
        return await withCheckedContinuation { continuation in
            task.sendPing { error in continuation.resume(returning: error == nil) }
        }
    }

    public func close() {
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        opened.yield(.success(()))
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        opened.yield(.failure(status == 401 ? HostSocketError.forgotten : (error ?? HostSocketError.closed)))
    }
}

/// One value after the other to one waiting reader (the socket's opening).
final class AsyncStreamBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value] = []
    private var waiter: CheckedContinuation<Value?, Never>?

    func yield(_ value: Value) {
        lock.lock()
        if let waiter {
            self.waiter = nil
            lock.unlock()
            waiter.resume(returning: value)
        } else {
            values.append(value)
            lock.unlock()
        }
    }

    func next() async -> Value? {
        await withCheckedContinuation { continuation in
            lock.lock()
            if !values.isEmpty {
                let value = values.removeFirst()
                lock.unlock()
                continuation.resume(returning: value)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }
}

/// Runs async work one after the other (the frames of a socket go out in the order they were made).
actor SerialSender {
    private var tail: Task<Void, Error>?

    func run(_ work: @escaping @Sendable () async throws -> Void) async throws {
        let before = tail
        let task = Task {
            _ = try? await before?.value
            try await work()
        }
        tail = task
        try await task.value
    }
}
