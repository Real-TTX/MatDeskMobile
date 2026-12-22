import CoreVideo
import XCTest
@testable import DeskHost

/// The picture of a running session when the encoder does not do its work: VideoToolbox can break for good (kVTInvalidSessionErr, kVTVideoEncoderMalfunctionErr), and the
/// supporter would look at a picture that stands still until the session ends.
final class PictureTests: XCTestCase {
    private typealias Sent = HandshakeTests.Sent
    private var folder: URL!
    private var bridge: Bridge!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        bridge = Bridge(folder: folder)
    }

    override func tearDown() {
        bridge = nil
        try? FileManager.default.removeItem(at: folder)
    }

    /// Says what the test wants for its first pictures; then it does what a real one does.
    private final class TestEncoder: VideoEncoder {
        let size: PixelSize
        private let real: VideoEncoder?
        private var says: [EncodedPicture]
        private let goes: (String) -> Void

        init(_ real: VideoEncoder?, size: PixelSize, says: [EncodedPicture], goes: @escaping (String) -> Void) {
            self.real = real
            self.size = size
            self.says = says
            self.goes = goes
        }

        deinit { goes(String(cString: __dispatch_queue_get_label(nil))) }

        func encode(_ buffer: CVPixelBuffer, key: Bool, done: @escaping (EncodedPicture) -> Void) {
            if says.isEmpty { real?.encode(buffer, key: key, done: done); return }
            let word = says.removeFirst()
            DispatchQueue.global().async { done(word) }
        }
    }

    /// The encoders in the order the host asks for them; nil: it cannot be made. After the last one every encoder works.
    private final class Encoders: @unchecked Sendable {
        private let lock = NSLock()
        private var next: [[EncodedPicture]?]
        private var count = 0
        private var labels: [String] = []

        init(_ next: [[EncodedPicture]?]) { self.next = next }

        var asked: Int { lock.withLock { count } }
        /// The queues they were let go on.
        var gone: [String] { lock.withLock { labels } }

        func make(_ size: PixelSize, _ bitrate: Int, _ rate: Double) -> VideoEncoder? {
            let says: [EncodedPicture]? = lock.withLock {
                count += 1
                return next.isEmpty ? [] : next.removeFirst()
            }
            guard let says else { return nil }
            return TestEncoder(H264Encoder(size: size, bitrate: bitrate, framesPerSecond: rate), size: size, says: says) { label in
                self.lock.withLock { self.labels.append(label) }
            }
        }
    }

    /// A host whose session the person allowed, with its screen open; the viewer answers every picture.
    private func watched(_ encoders: Encoders, _ sent: Sent) async -> QuickDeskHost {
        bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna")
        let config = HostConfig(target: QuickDeskTarget(server: URL(string: "https://desk.example.invalid")!), deviceName: "iPhone", device: "phone", version: "0",
                                password: "Ab3xYz", pcKey: nil, registration: nil, screen: PixelSize(width: 320, height: 640))
        let host = QuickDeskHost(config: config, role: .broadcast, bridge: bridge) { _ in false }
        host.makeEncoder = { encoders.make($0, $1, $2) }
        host.outlet = { [weak host] frame in
            sent.add(frame)
            if frame.op == "screen.video" { await host?.handle(.event("screen.ack", ["session": "session-1", "seq": frame.int("seq")])) }
        }
        let screen: [String: Any] = ["picture": "h264", "quality": "auto", "maxWidth": 2560]
        await host.handle(.event("desk.handover", ["session": "session-1", "viewer": "Anna", "mode": "view", "screen": screen]))
        return host
    }

    /// A screen that moves until `done`.
    private func move(_ host: QuickDeskHost, until what: String, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(15)
        while !done() {
            if Date() > end { XCTFail("no \(what)"); return }
            host.submit(try picture(320, 640), orientation: .up)
            try await Task.sleep(nanoseconds: 33_000_000)
        }
    }

    func testAnEncoderThatFailsIsReplacedAndTheNewOneBeginsWithAKeyPicture() async throws {
        let encoders = Encoders([[.failed]]), sent = Sent()
        let host = await watched(encoders, sent)
        host.submit(try picture(320, 640), orientation: .up)
        try await until("the failure") { encoders.asked == 1 }
        // the screen stands still: its last picture is still owed
        try await until("the picture") { host.refresh(); return sent.ops.contains("screen.video") }
        XCTAssertEqual(encoders.asked, 2)
        let first = try XCTUnwrap(sent.frames.first { $0.op == "screen.video" })
        XCTAssertTrue(first.bool("key"))
        XCTAssertTrue(AnnexB.unitTypes(first.payload).contains(5))
        XCTAssertEqual(first.int("seq"), 1, "the failed one has no number")
        XCTAssertFalse(sent.ops.contains("screen.status"), "nobody hears of a single one")
    }

    /// It lasts for a while, whether the encoder is broken or cannot even be made: the supporter hears why nothing moves, once, and then that it goes on.
    func testAFailureThatLastsIsSaidOnce() async throws {
        let encoders = Encoders([[.failed], nil, [.failed], [.failed], nil, [.failed], [.failed]]), sent = Sent()
        let host = await watched(encoders, sent)
        let begun = Date()
        try await move(host, until: "the picture") { sent.ops.contains("screen.video") }
        XCTAssertEqual(encoders.asked, 8, "a new one after every failure")
        XCTAssertGreaterThan(Date().timeIntervalSince(begun), 1, "but not with every picture of a moving screen")
        let ops = sent.ops, words = sent.frames.filter { $0.op == "screen.status" }
        XCTAssertEqual(words.map { $0.text("state") }, ["error", "ok"])
        XCTAssertEqual(words.first?.text("session"), "session-1")
        XCTAssertLessThan(try XCTUnwrap(ops.lastIndex(of: "screen.status")), try XCTUnwrap(ops.firstIndex(of: "screen.video")))
    }

    /// An encoder that leaves pictures out keeps to its rate: nothing is wrong with it.
    func testAPictureTheEncoderLeftOutIsNoFailure() async throws {
        let encoders = Encoders([Array(repeating: .dropped, count: 8)]), sent = Sent()
        let host = await watched(encoders, sent)
        try await move(host, until: "the picture") { sent.ops.contains("screen.video") }
        XCTAssertEqual(encoders.asked, 1)
        XCTAssertFalse(sent.ops.contains("screen.status"))
        XCTAssertEqual(sent.frames.first { $0.op == "screen.video" }?.bool("key"), true)
    }

    /// The viewer asks for another quality again and again while the screen moves. An encoder that goes waits for its pictures under way: on another thread, or under the
    /// lock the pictures need, that could stand still for good.
    func testAnEncoderGoesOnlyWhereThePicturesAreMade() async throws {
        let encoders = Encoders([]), sent = Sent()
        let host = await watched(encoders, sent)
        for round in 1...6 {
            let shown = sent.ops.filter { $0 == "screen.video" }.count
            await host.handle(.event("screen.config", ["session": "session-1", "quality": round % 2 == 0 ? "auto" : "medium"]))
            try await move(host, until: "a picture in round \(round)") { sent.ops.filter { $0 == "screen.video" }.count > shown + 1 }
        }
        XCTAssertGreaterThanOrEqual(encoders.asked, 6)
        XCTAssertGreaterThanOrEqual(encoders.gone.count, 5)
        XCTAssertEqual(Set(encoders.gone), ["info.schmoldt.quickdesk.pictures"])
        // the last one goes with the host, wherever that is
        withExtendedLifetime(host) {}
    }
}
