import Network
import XCTest
@testable import DeskHost

/// The ping of a connection: it has a time, and it answers once however often URLSession calls its handler.
final class HostSocketTests: XCTestCase {
    func testAnAnsweredPingIsTrue() async throws {
        let server = try PingServer(answers: true)
        defer { server.stop() }
        let socket = HostSocket()
        try await socket.connect(try await server.start(), token: "mdq_test")
        let answered = await socket.ping(within: 5)
        XCTAssertTrue(answered)
        socket.close()
        let afterwards = await socket.ping(within: 5)
        XCTAssertFalse(afterwards, "a closed one says so at once")
    }

    /// A dead spot, airplane mode: nothing says that the connection is gone. The host closes it then, and its reading ends (it connects again).
    func testAPingWithoutAnAnswerGivesUpAndTheReadingEnds() async throws {
        let server = try PingServer(answers: false)
        defer { server.stop() }
        let socket = HostSocket()
        try await socket.connect(try await server.start(), token: "mdq_test")
        let ended = expectation(description: "the reading ends")
        let reading = Task {
            while await socket.receive() != nil {}
            ended.fulfill()
        }
        let begun = Date()
        let answered = await socket.ping(within: 0.5)
        XCTAssertFalse(answered)
        XCTAssertLessThan(Date().timeIntervalSince(begun), 3)
        socket.close()
        await fulfillment(of: [ended], timeout: 5)
        await reading.value
    }

    /// Behind the pictures on a slow line the answer takes its time; what the viewer says meanwhile proves that the connection lives.
    func testAFrameOfTheServerIsASignOfLife() async throws {
        let server = try PingServer(answers: false)
        defer { server.stop() }
        let socket = HostSocket()
        try await socket.connect(try await server.start(), token: "mdq_test")
        let reading = Task { while await socket.receive() != nil {} }
        let ping = Task { await socket.ping(within: 2) }
        try await Task.sleep(nanoseconds: 200_000_000)
        server.say(.event("screen.ack", ["session": "session-1", "seq": 1]))
        let lives = await ping.value
        XCTAssertTrue(lives)
        socket.close()
        await reading.value
    }

    /// "End", "New password" or another address closes the socket while a ping is under way: URLSession then calls the ping's handler, on some versions twice - a second
    /// resume of the continuation would end this process.
    func testClosingWithAPingUnderWayEndsItOnce() async throws {
        let server = try PingServer(answers: false)
        defer { server.stop() }
        let url = try await server.start()
        for _ in 0..<10 {
            let socket = HostSocket()
            try await socket.connect(url, token: "mdq_test")
            let pings = (0..<3).map { _ in Task { await socket.ping(within: 1) } }
            try await Task.sleep(nanoseconds: 20_000_000)
            socket.close()
            for ping in pings {
                let answered = await ping.value
                XCTAssertFalse(answered)
            }
        }
    }

    // ---- it goes when it is closed ----

    /// A URLSession holds its delegate until it is invalidated: without a network every attempt left a pair behind, for hours, in an extension that has 50 MB.
    func testASocketThatDidNotOpenGoes() async throws {
        weak var gone: HostSocket?
        do {
            let socket = HostSocket()
            gone = socket
            // nothing listens there
            try await socket.connect(URL(string: "ws://127.0.0.1:1/")!, token: "mdq_test")
            XCTFail("no server, no socket")
        } catch {
            XCTAssertNotEqual(error as? HostSocketError, .forgotten)
        }
        try await until("the end of the socket") { gone == nil }
    }

    /// Also when the server does not answer the closing any more: a connection that died.
    func testAClosedSocketGoes() async throws {
        for answers in [true, false] {
            let server = try PingServer(answers: answers)
            defer { server.stop() }
            weak var gone: HostSocket?
            do {
                let socket = HostSocket()
                gone = socket
                try await socket.connect(try await server.start(), token: "mdq_test")
                socket.close()
                socket.close()
            }
            try await until("the end of the socket (the server answers: \(answers))") { gone == nil }
        }
    }

    /// The line dies while pictures go out: they are stuck in it when the ping gives up. Their sending ends with the socket - the host makes no next picture before that -,
    /// and the socket goes.
    func testPicturesThatAreStuckEndWithTheSocket() async throws {
        let server = try PingServer(answers: false)
        defer { server.stop() }
        weak var gone: HostSocket?
        do {
            let socket = HostSocket()
            gone = socket
            try await socket.connect(try await server.start(), token: "mdq_test")
            let sent = Seen()
            let stuck = Task {
                for number in 0..<20 {
                    do {
                        try await socket.send(.event("screen.video", ["session": "session-1", "seq": number], payload: Data(count: 3_000_000)))
                    } catch {
                        sent.problem = "stuck at \(number)"
                        return
                    }
                }
            }
            try await Task.sleep(nanoseconds: 500_000_000)
            XCTAssertNil(sent.problem)
            let begun = Date()
            socket.close()
            await stuck.value
            XCTAssertNotNil(sent.problem, "nobody took sixty megabytes")
            XCTAssertLessThan(Date().timeIntervalSince(begun), 3)
        }
        try await until("the end of the socket") { gone == nil }
    }

    func testAClosedSocketDoesNotConnectAnyMore() async throws {
        let server = try PingServer(answers: true)
        defer { server.stop() }
        let socket = HostSocket()
        socket.close()
        do {
            try await socket.connect(try await server.start(), token: "mdq_test")
            XCTFail("it was ended before it began")
        } catch {
            XCTAssertEqual(error as? HostSocketError, .closed)
        }
        let frame = await socket.receive()
        XCTAssertNil(frame)
    }

    /// "Other address" while a server takes the connection but says nothing: the attempt ends with its task, not after its time.
    func testCancellingEndsTheConnecting() async throws {
        let silent = try NWListener(using: .tcp, on: .any)
        silent.newConnectionHandler = { $0.start(queue: .global()) }
        let port = try await silent.startedPort(on: .global())
        defer { silent.cancel() }
        let connecting = Task { try await HostSocket().connect(URL(string: "ws://127.0.0.1:\(port)/")!, token: "mdq_test") }
        try await Task.sleep(nanoseconds: 200_000_000)
        let begun = Date()
        connecting.cancel()
        let ended = await connecting.result
        XCTAssertLessThan(Date().timeIntervalSince(begun), 3)
        XCTAssertThrowsError(try ended.get())
    }

    func testOnlyTheFirstWordCounts() async {
        let first = await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
            let once = Once(continuation)
            once.resume(1)
            once.resume(2)
        }
        XCTAssertEqual(first, 1)
    }
}

/// Takes the connection; with `answers: false` it says nothing by itself afterwards, not even to a close - like a network that is gone.
private final class PingServer: @unchecked Sendable {
    private let listener: NWListener
    private let answers: Bool
    private let queue = DispatchQueue(label: "test-ping-server")
    private let lock = NSLock()
    private var connections: [NWConnection] = []

    init(answers: Bool) throws {
        self.answers = answers
        listener = try webSocketListener(answersPings: answers)
    }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.lock.withLock { self.connections.append(connection) }
            connection.start(queue: self.queue)
            if self.answers { self.read(connection) }
        }
        return URL(string: "ws://127.0.0.1:\(try await listener.startedPort(on: queue))/")!
    }

    func say(_ frame: AgentFrame) {
        for connection in lock.withLock({ connections }) { connection.say(frame) }
    }

    func stop() {
        listener.cancel()
        for connection in lock.withLock({ connections }) { connection.cancel() }
    }

    private func read(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] _, _, _, error in
            if error == nil { self?.read(connection) }
        }
    }
}
