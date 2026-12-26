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
        // only on a real machine: in the virtual ones of GitHub the footprint of the process jumps by hundreds of MB either way (26.12.2026: -112 MB in a test without a
        // single picture, then +261 MB here; the Mac mini says +11 MB) - every push runs on the Mac mini
        if !isVirtualMachine { XCTAssertLessThan(seen.grownMegabytes, 40, "the extension has 50 MB for everything") }
    }

    // ---- the server brings a session with the connection: it goes on only when the person allowed it ----

    /// The word of the server alone opens nothing: it says a session was allowed, but nobody was asked on this device.
    func testASessionNobodyAllowedIsRefusedAndShowsNothing() async throws {
        let seen = try await comesBack(claims: true) { _, _ in }
        XCTAssertEqual(seen.asked, 0)
        XCTAssertNil(seen.viewer)
        XCTAssertTrue(seen.ops.contains("screen.ended"), "its viewer hears that it is over")
        XCTAssertFalse(seen.ops.contains("screen.monitor") || seen.ops.contains("screen.video"), "\(seen.ops)")
    }

    /// "End" while the connection breaks: the viewer's server never hears of it and brings the session back with the next connection.
    func testAnEndedSessionDoesNotComeBackWithTheConnection() async throws {
        let seen = try await comesBack { host, server in
            server.cut()
            host.endSession()
        }
        XCTAssertEqual(seen.asked, 1)
        XCTAssertNil(seen.viewer, "it stays over")
        XCTAssertTrue(seen.ops.contains("screen.ended"), "the word that got lost is said again")
        XCTAssertFalse(seen.ops.contains("screen.monitor") || seen.ops.contains("screen.video"), "\(seen.ops)")
    }

    /// The connection broke, nobody ended anything: the supporter goes on seeing the screen, and the person is not asked a second time.
    func testAnAllowedSessionComesBackWithTheConnection() async throws {
        let seen = try await comesBack { _, server in server.cut() }
        XCTAssertEqual(seen.asked, 1, "the person was asked once")
        XCTAssertEqual(seen.viewer, "Anna")
        XCTAssertTrue(seen.ops.contains("screen.video"), "\(seen.ops)")
        XCTAssertFalse(seen.ops.contains("screen.ended"))
    }

    /// The supporter chose "low" because the line is slow, and it breaks: the server brings the session back with the screen.open it began with, and the full picture came
    /// over the slow line again.
    func testThePictureTheSupporterChoseComesBackWithTheConnection() async throws {
        let seen = try await comesBack { host, server in
            try await until("the picture as it was opened") { server.widths.count == 1 }
            server.say(.event("screen.config", ["session": TestDeskServer.session, "quality": "low"]))
            let screen = try picture(1320, 2868)
            try await until("the smaller picture") {
                host.submit(screen, orientation: .up)
                return server.widths.count == 2
            }
            server.cut()
        }
        XCTAssertEqual(seen.viewer, "Anna")
        XCTAssertEqual(seen.widths, [882, 660, 660])
    }

    /// "Stop sharing", the red symbol of iOS, the screen that locks: the word was sent off and the socket closed in the next line. It never arrived, and the supporter read
    /// "The connection to the host was lost" - a fault, so he tried again. Also when the session was ended right before, here or in the app: then that word is on its way.
    func testTheLastWordGoesOutBeforeTheConnectionCloses() async throws {
        let before: [(String, @Sendable (QuickDeskHost, Bridge) -> Void)] = [
            ("nothing", { _, _ in }),
            ("“End” here", { host, _ in host.endSession() }),
            ("“End” in the app", { host, bridge in
                bridge.revoke()
                Task { await host.hold() }
            }),
        ]
        for (name, happens) in before {
            let server = try TestDeskServer(claims: true)
            let port = try await server.start()
            defer { server.stop() }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let bridge = Bridge(folder: folder)
            bridge.allowed = AllowedSession(session: TestDeskServer.session, viewer: "Anna")
            let host = QuickDeskHost(config: configuration(port), role: .broadcast, bridge: bridge) { _ in false }
            let runs = Task { await host.run() }
            try await until("the session") { host.status.viewer == "Anna" }
            happens(host, bridge)
            // as SampleHandler.stop does it
            host.endSharing()
            runs.cancel()
            await runs.value
            try await until("the word, before it: \(name)", seconds: 3) { server.ops.contains("screen.ended") }
        }
    }

    private struct Return {
        var asked = 0
        var viewer: String?
        var ops: [String] = []
        var widths: [Int] = []
    }

    /// The broadcast's host with an allowed session (`claims`: the server only says so) - then `happens`, and the server moves the session to the next connection.
    private func comesBack(claims: Bool = false, _ happens: (QuickDeskHost, TestDeskServer) async throws -> Void) async throws -> Return {
        let server = try TestDeskServer(holdsOn: true, claims: claims)
        let port = try await server.start()
        defer { server.stop() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let count = Counter()
        let host = QuickDeskHost(config: configuration(port), role: .broadcast, bridge: Bridge(folder: folder)) { _ in count.add(); return true }
        let runs = Task { await host.run() }
        if !claims {
            try await until("the session") { server.accepted }
            host.submit(try picture(1320, 2868), orientation: .up)
        }
        try await happens(host, server)
        try await until("the session on the next connection") { server.moved }
        // a screen that moves meanwhile
        for _ in 0..<20 {
            host.submit(try picture(1320, 2868), orientation: .up)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let seen = Return(asked: count.value, viewer: host.status.viewer, ops: server.ops, widths: server.widths)
        runs.cancel()
        await runs.value
        return seen
    }

    func testTheAppLetsGoByItselfOnlyLongAfterTheBroadcastIsOnline() {
        let now = Date()
        XCTAssertFalse(HostTurn.appLetsGo(broadcast: nil, onlineSince: nil, now: now))
        XCTAssertFalse(HostTurn.appLetsGo(broadcast: HostStatus(phase: .starting), onlineSince: nil, now: now), "alive is not connected")
        XCTAssertFalse(HostTurn.appLetsGo(broadcast: HostStatus(phase: .online), onlineSince: now, now: now), "the server closes the app's socket")
        XCTAssertTrue(HostTurn.appLetsGo(broadcast: HostStatus(phase: .online), onlineSince: now.addingTimeInterval(-HostTurn.patience), now: now))
        XCTAssertTrue(HostTurn.appLetsGo(broadcast: HostStatus(phase: .online), onlineSince: now.addingTimeInterval(3600), now: now), "the clock was set back meanwhile")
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
        let config = configuration(port)
        let count = Counter()
        let app = QuickDeskHost(config: config, role: .app, bridge: bridge) { _ in count.add(); return true }
        app.mayConnect = { !(bridge.status?.isAlive == true) }
        let appRuns = Task { await app.run() }
        try await until("the app's session") { server.accepted }

        // the broadcast starts, as SampleHandler does it: it says at once that it lives, then it connects
        let before = footprint()
        let broadcast = QuickDeskHost(config: config, role: .broadcast, bridge: bridge) { _ in count.add(); return false }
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

    private func configuration(_ port: UInt16) -> HostConfig {
        HostConfig(target: QuickDeskTarget(server: URL(string: "http://127.0.0.1:\(port)")!), deviceName: "iPhone", device: "phone", version: "0.1.0",
                   password: "Ab3xYz", pcKey: nil, registration: QuickRegistration(deskId: "123456789", attachToken: "mdq_test", expiresIfIdle: 120),
                   screen: PixelSize(width: 1320, height: 2868))
    }

    private var isVirtualMachine: Bool {
        var present: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0 && present == 1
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
/// `holdsOn`: a closed socket counts as open, as a connection that broke without a word does for a while. `claims`: it says from the start that somebody was allowed.
private final class TestDeskServer: @unchecked Sendable {
    static let session = "takeover-session-1"
    private let holdsOn: Bool
    private let claims: Bool
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test-desk-server")
    private let lock = NSLock()
    private var current: NWConnection?
    private var isAccepted = false, isMoved = false, hasKey = false
    private var count = 0
    private var said: [String] = []
    private var announced: [Int] = []

    var accepted: Bool { lock.withLock { isAccepted } }
    var moved: Bool { lock.withLock { isMoved } }
    var keyPicture: Bool { lock.withLock { hasKey } }
    var sockets: Int { lock.withLock { count } }
    /// What came on the socket the session was moved to.
    var ops: [String] { lock.withLock { said } }
    /// How wide the pictures are, as the host announced them - on every socket, one after the other.
    var widths: [Int] { lock.withLock { announced } }

    init(holdsOn: Bool = false, claims: Bool = false) throws {
        self.holdsOn = holdsOn
        self.claims = claims
        listener = try webSocketListener()
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in self?.take(connection) }
        return try await listener.startedPort(on: queue)
    }

    func stop() {
        listener.cancel()
        lock.withLock { current }?.cancel()
    }

    /// The connection breaks.
    func cut() { lock.withLock { current }?.cancel() }

    /// The supporter says something.
    func say(_ frame: AgentFrame) { lock.withLock { current }?.say(frame) }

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
                self.lock.withLock { if self.current === connection, !self.holdsOn { self.current = nil; self.isAccepted = false } }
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
            connection.say(AgentFrame(id: 7, kind: "req", op: "screen.open", data: ["session": TestDeskServer.session, "picture": "h264", "quality": "auto", "maxWidth": 2560]))
        case "screen.open":
            lock.withLock { isAccepted = true }
        default:
            guard lock.withLock({ current === connection }) else { return }
            lock.withLock {
                if frame.op == "screen.monitor" { announced.append(frame.int("videoWidth")) }
                guard isMoved else { return }
                said.append(frame.op)
                if frame.op == "screen.video", frame.bool("key"), AnnexB.unitTypes(frame.payload).contains(5) { hasKey = true }
            }
            if frame.op == "screen.video" { connection.say(.event("screen.ack", ["session": TestDeskServer.session, "seq": frame.int("seq")])) }
        }
    }

    private func attach(_ connection: NWConnection) {
        let (before, moves) = lock.withLock { () -> (NWConnection?, Bool) in
            let before = current
            let moves = claims || (before != nil && isAccepted)
            current = connection
            if moves { isMoved = true }
            return (before, moves)
        }
        before?.cancel()
        if moves {
            connection.say(.event("desk.handover", ["session": TestDeskServer.session, "viewer": "Anna", "mode": "view",
                                                    "screen": ["picture": "h264", "quality": "auto", "maxWidth": 2560]]))
        } else if before == nil, lock.withLock({ count }) == 1 {
            connection.say(.event("desk.hello", ["session": TestDeskServer.session, "viewer": "Anna", "server": "Test", "inviteOwner": true]))
        }
    }
}
