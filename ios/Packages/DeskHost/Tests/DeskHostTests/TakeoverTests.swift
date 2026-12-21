import CoreVideo
import Network
import XCTest
@testable import DeskHost

/// The turn from the app's host to the broadcast's, over real sockets: a small desk server of the tests that does with the two sockets what Matgate's
/// DeskRegistry.Attach does (step 17 B) - and nothing for a session whose socket was closed before the new one came.
final class TakeoverTests: XCTestCase {
    /// What happened on 21.12.2026 on a real iPhone: the app hung up as soon as the extension said it lives.
    func testAnAppThatHangsUpAtOnceLosesTheSession() async throws {
        let seen = try await takeover { broadcast, _ in broadcast?.isAlive == true }
        XCTAssertFalse(seen.moved, "the session ended with the app's socket")
        XCTAssertFalse(seen.picture)
    }

    /// The app holds on (HostTurn): the session moves, and the supporter gets the picture - also when the screen stands still and its only picture came before the
    /// session did.
    func testTheSessionMovesToTheBroadcastAndTheStandingScreenIsShown() async throws {
        let seen = try await takeover { broadcast, since in HostTurn.appLetsGo(broadcast: broadcast, onlineSince: since) }
        XCTAssertTrue(seen.moved, "the server moved the allowed session to the broadcast's socket")
        XCTAssertTrue(seen.monitor, "the picture is announced")
        XCTAssertTrue(seen.picture, "a key picture of the one picture the screen gave")
        XCTAssertEqual(seen.asked, 1, "the person was asked once")
        XCTAssertEqual(seen.app, .stopped, "the app's host stopped when the server closed its socket, and did not take the connection back")
        XCTAssertEqual(seen.sockets, 2)
        XCTAssertLessThan(seen.grownMegabytes, 40, "the extension has 50 MB for everything")
    }

    func testTheAppLetsGoByItselfOnlyLongAfterTheBroadcastIsOnline() {
        let now = Date()
        XCTAssertFalse(HostTurn.appLetsGo(broadcast: nil, onlineSince: nil, now: now))
        XCTAssertFalse(HostTurn.appLetsGo(broadcast: HostStatus(phase: .starting), onlineSince: nil, now: now), "alive is not connected")
        XCTAssertFalse(HostTurn.appLetsGo(broadcast: HostStatus(phase: .online), onlineSince: now, now: now), "the server closes the app's socket")
        XCTAssertTrue(HostTurn.appLetsGo(broadcast: HostStatus(phase: .online), onlineSince: now.addingTimeInterval(-HostTurn.patience), now: now))
        XCTAssertFalse(HostTurn.appLetsGo(broadcast: HostStatus(phase: .stopped), onlineSince: now.addingTimeInterval(-60), now: now))
    }

    // ----

    private struct Outcome {
        var moved = false, monitor = false, picture = false
        var asked = 0, sockets = 0
        var app = HostStatus.Phase.starting
        var grownMegabytes = 0.0
    }

    private func takeover(_ letsGo: @escaping @Sendable (HostStatus?, Date?) -> Bool) async throws -> Outcome {
        let server = try TestDeskServer()
        let port = try await server.start()
        defer { server.stop() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bridge = Bridge(folder: folder)
        let config = HostConfig(target: QuickDeskTarget(server: URL(string: "http://127.0.0.1:\(port)")!), deviceName: "iPhone", device: "phone", version: "0.1.0",
                                password: "Ab3xYz", pcKey: nil, registration: QuickRegistration(deskId: "123456789", attachToken: "mdq_test", expiresIfIdle: 120),
                                screen: PixelSize(width: 1320, height: 2868))
        let count = Counter()
        let app = QuickDeskHost(config: config, role: .app) { _ in count.add(); return true }
        app.mayConnect = { !(bridge.status?.isAlive == true) }
        let appRuns = Task { await app.run() }
        try await until("the app's session") { server.accepted }

        // the broadcast starts, as SampleHandler does it: it says at once that it lives, then it connects
        let before = footprint()
        let broadcast = QuickDeskHost(config: config, role: .broadcast) { _ in count.add(); return false }
        broadcast.changed = { bridge.status = $0 }
        bridge.status = broadcast.status
        // the one picture of a screen that stands still comes before the connection
        broadcast.submit(try picture(1320, 2868), orientation: .up)
        // the app looks at the status, as AppModel.readStatus does
        let watch = Task {
            var since: Date?
            while !Task.isCancelled {
                if bridge.status?.phase == .online { since = since ?? Date() } else { since = nil }
                if letsGo(bridge.status, since) { appRuns.cancel() }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        let broadcastRuns = Task { await broadcast.run() }
        try? await until("the picture", seconds: 5) { server.ops.contains("screen.video") }
        // a screen that moves for two seconds
        if server.ops.contains("screen.video") {
            for _ in 0..<60 {
                broadcast.submit(try picture(1320, 2868), orientation: .up)
                try await Task.sleep(nanoseconds: 33_000_000)
            }
        }
        var outcome = Outcome()
        outcome.grownMegabytes = footprint() - before
        outcome.moved = server.moved
        outcome.monitor = server.ops.contains("screen.monitor")
        outcome.picture = server.keyPicture
        outcome.asked = count.value
        outcome.sockets = server.sockets
        outcome.app = app.status.phase
        print("takeover: moved \(outcome.moved), picture \(outcome.picture), pictures \(server.ops.filter { $0 == "screen.video" }.count), +\(String(format: "%.1f", outcome.grownMegabytes)) MB")
        watch.cancel()
        appRuns.cancel()
        broadcastRuns.cancel()
        _ = await (appRuns.value, broadcastRuns.value)
        return outcome
    }

    private func until(_ what: String, seconds: Double = 10, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { throw NSError(domain: "takeover", code: 1, userInfo: [NSLocalizedDescriptionKey: "no \(what) within \(seconds) s"]) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func picture(_ width: Int, _ height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary, &buffer)
        let made = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(made, [])
        for plane in 0..<2 {
            memset(CVPixelBufferGetBaseAddressOfPlane(made, plane), Int32.random(in: 60...180), CVPixelBufferGetBytesPerRowOfPlane(made, plane) * CVPixelBufferGetHeightOfPlane(made, plane))
        }
        CVPixelBufferUnlockBaseAddress(made, [])
        return made
    }

    private func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var number = 0
    var value: Int { lock.withLock { number } }
    func add() { lock.withLock { number += 1 } }
}

/// One desk id, one supporter: the first socket's host is asked and its screen opened; the next socket takes the accepted session over when the one before is still open.
private final class TestDeskServer: @unchecked Sendable {
    static let session = "takeover-session-1"
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test-desk-server")
    private let lock = NSLock()
    private var current: NWConnection?
    private var isAccepted = false, isMoved = false, hasKey = false
    private var count = 0
    private var said: [String] = []

    var accepted: Bool { lock.withLock { isAccepted } }
    var moved: Bool { lock.withLock { isMoved } }
    var keyPicture: Bool { lock.withLock { hasKey } }
    var sockets: Int { lock.withLock { count } }
    /// What came on the socket the session was moved to.
    var ops: [String] { lock.withLock { said } }

    init() throws {
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listener = try NWListener(using: parameters, on: .any)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in self?.take(connection) }
        let ready = AsyncStreamBox<Bool>()
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.yield(true) }
            if case .failed = state { ready.yield(false) }
        }
        listener.start(queue: queue)
        guard await ready.next() == true, let port = listener.port?.rawValue else { throw HostSocketError.closed }
        return port
    }

    func stop() {
        listener.cancel()
        lock.withLock { current }?.cancel()
    }

    private func take(_ connection: NWConnection) {
        lock.withLock { count += 1 }
        connection.start(queue: queue)
        receive(connection)
    }

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            let kind = (context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata)?.opcode
            if error != nil || kind == .close || data == nil {
                // the socket is gone: a session on it ends (DeskRelay), nothing is left to move
                self.lock.withLock { if self.current === connection { self.current = nil; self.isAccepted = false } }
                return
            }
            if let data, let frame = try? AgentWire.decode(data) { self.handle(frame, connection) }
            self.receive(connection)
        }
    }

    private func handle(_ frame: AgentFrame, _ connection: NWConnection) {
        switch frame.op {
        case "hello":
            // the way to a real server takes time: the app's hanging up arrives before the new host's hello
            queue.asyncAfter(deadline: .now() + (lock.withLock { current } == nil ? 0 : 0.2)) { self.attach(connection) }
        case "desk.accepted":
            send(AgentFrame(id: 7, kind: "req", op: "screen.open", data: ["session": TestDeskServer.session, "picture": "h264", "quality": "auto", "maxWidth": 2560]), connection)
        case "screen.open":
            lock.withLock { isAccepted = true }
        default:
            guard lock.withLock({ current === connection && isMoved }) else { return }
            lock.withLock {
                said.append(frame.op)
                if frame.op == "screen.video", frame.bool("key"), AnnexB.unitTypes(frame.payload).contains(5) { hasKey = true }
            }
            if frame.op == "screen.video" { send(.event("screen.ack", ["session": TestDeskServer.session, "seq": frame.int("seq")]), connection) }
        }
    }

    private func attach(_ connection: NWConnection) {
        let (before, moves) = lock.withLock { () -> (NWConnection?, Bool) in
            let before = current
            let moves = before != nil && isAccepted
            current = connection
            if moves { isMoved = true }
            return (before, moves)
        }
        if let before {
            before.cancel()
            if moves {
                send(.event("desk.handover", ["session": TestDeskServer.session, "viewer": "Anna", "mode": "view",
                                              "screen": ["picture": "h264", "quality": "auto", "maxWidth": 2560]]), connection)
            }
        } else if lock.withLock({ count }) == 1 {
            send(.event("desk.hello", ["session": TestDeskServer.session, "viewer": "Anna", "server": "Test", "inviteOwner": true]), connection)
        }
    }

    private func send(_ frame: AgentFrame, _ connection: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
        connection.send(content: AgentWire.encode(frame), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }
}
