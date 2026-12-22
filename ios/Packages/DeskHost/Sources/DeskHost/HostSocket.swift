import Foundation

public enum HostSocketError: Error, Equatable {
    /// 401 at the attach: the server forgot the token (the id ran out) - register again.
    case forgotten
    case closed
}

/// The attach socket of a host (GET /api/desk/attach, `Authorization: Bearer mdq_…`): one binary WebSocket message per AgentFrame. Sends are kept in order.
///
/// One socket is one attempt. Its URLSession holds it (as the delegate) until it is invalidated: whoever connected it has to `close()` it, however the attempt went - else
/// the two stay in memory for good, a pair more with every attempt while there is no network.
public final class HostSocket: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let opened = AsyncStreamBox<Result<Void, Error>>()
    private let sendQueue = SerialSender()
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var isOpen = false
    private var isClosed = false
    /// How many messages came: a sign of life for `ping`.
    private var received = 0

    /// Opens the socket; throws `.forgotten` for a 401. One that does not open, or whose task is cancelled meanwhile, is closed.
    public func connect(_ url: URL, token: String) async throws {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 30
        let begun: URLSessionWebSocketTask? = lock.withLock {
            guard !isClosed, session == nil else { return nil }
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            let task = session.webSocketTask(with: request)
            task.maximumMessageSize = AgentWire.maxMessageBytes + 1024
            self.session = session
            self.task = task
            return task
        }
        guard let begun else { throw HostSocketError.closed }
        begun.resume()
        let answer = await withTaskCancellationHandler { await opened.next() } onCancel: { close() }
        if case .success = answer { return }
        close()
        if case .failure(let error) = answer { throw error }
        throw HostSocketError.closed
    }

    public func send(_ frame: AgentFrame) async throws {
        guard let task = lock.withLock({ task }) else { throw HostSocketError.closed }
        let message = AgentWire.encode(frame)
        try await sendQueue.run { try await task.send(.data(message)) }
    }

    /// The next frame; nil when the socket closed.
    public func receive() async -> AgentFrame? {
        guard let task = lock.withLock({ task }) else { return nil }
        while true {
            guard let message = try? await task.receive() else { return nil }
            lock.withLock { received += 1 }
            if case .data(let data) = message, let frame = try? AgentWire.decode(data) { return frame }
        }
    }

    /// How long a ping may take: a connection that died without a word (a dead spot, airplane mode) says nothing itself for a minute or longer.
    public static let pingPatience: TimeInterval = 10

    /// A ping every 20 seconds keeps the way open (proxies drop a quiet socket). False when nothing came back within the time: no answer, and no frame either - behind
    /// the pictures on a slow line the answer can take longer, but then the viewer's acknowledgements come.
    public func ping(within patience: TimeInterval = HostSocket.pingPatience) async -> Bool {
        let (open, before) = lock.withLock { (task, received) }
        guard let task = open else { return false }
        return await withCheckedContinuation { continuation in
            let answer = Once(continuation)
            task.sendPing { error in answer.resume(error == nil) }
            DispatchQueue.global().asyncAfter(deadline: .now() + patience) { answer.resume(self.lock.withLock { self.received } != before) }
        }
    }

    /// Ends it, whatever it is doing, and lets go of its URLSession; harmless when it is closed already.
    public func close() {
        let (session, task, wasOpen) = lock.withLock {
            defer {
                self.session = nil
                self.task = nil
                isClosed = true
            }
            return (self.session, self.task, isOpen)
        }
        guard let session, let task else { return }
        if wasOpen {
            // the server hears it
            task.cancel(with: .normalClosure, reason: nil)
            session.finishTasksAndInvalidate()
        } else {
            session.invalidateAndCancel()
        }
        opened.yield(.failure(HostSocketError.closed))
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        lock.withLock { isOpen = true }
        opened.yield(.success(()))
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        opened.yield(.failure(status == 401 ? HostSocketError.forgotten : (error ?? HostSocketError.closed)))
    }
}

/// Hands on the first answer only. The pong handler of a socket that is closed with a ping under way can be called twice, and a second resume ends the process.
final class Once<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Value, Never>?

    init(_ waiter: CheckedContinuation<Value, Never>) { self.waiter = waiter }

    func resume(_ value: Value) {
        let first = lock.withLock { () -> CheckedContinuation<Value, Never>? in
            defer { waiter = nil }
            return waiter
        }
        first?.resume(returning: value)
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
