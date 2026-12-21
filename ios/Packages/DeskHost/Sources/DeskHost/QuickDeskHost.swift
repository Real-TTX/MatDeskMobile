import CoreVideo
import Foundation
import ImageIO

/// The desk host of QuickDesk on the phone (Mat.Agent `Desk/DeskHost.cs` for a host that can only be watched): registers (POST /api/desk/quick, again when the server
/// forgot the token), connects outwards (/api/desk/attach) and says its hello, answers the handshake (DeskHandshake) and the screen (ScreenStream), and connects
/// again with a growing pause when the connection breaks.
///
/// Two of them take turns on the same registration (docs/CONCEPT.md › 2): the APP's (role .app) while QuickDesk is open and nothing is shared - the device is online,
/// can be found and asked, but has no picture yet (it answers screen.open, the viewer waits). The BROADCAST EXTENSION's (role .broadcast) while the screen is shared:
/// its attach takes the server's socket over (the app's host stops, `mayConnect`), and the server moves the accepted session with it (both say "handover", Matgate
/// step 17 B) and says desk.handover: the extension goes on with that session and its screen - the viewer only sees the picture begin. A server from before step 17 B
/// ends the session instead; then the approval the app kept (Bridge.approval) lets the extension take the supporter's next connection without a second question.
public final class QuickDeskHost: @unchecked Sendable {
    public enum Role: Sendable { case app, broadcast }

    public let role: Role
    /// Asked before every connection attempt: false ends run() (the app's host, once the broadcast's host is there).
    public var mayConnect: (@Sendable () -> Bool)?
    public static let deskFeatures = ["viewmode", "viewonly", "handover"]
    public static let pingEvery: UInt64 = 20

    private var config: HostConfig
    private let api: DeskServerAPI
    private let lock = NSLock()
    private var socket: HostSocket?
    private var stream: ScreenStream?
    private var screen: PixelSize
    private var registration: QuickRegistration?
    private var phase: HostStatus.Phase = .starting
    private var problem: String?
    private var since: Date?
    private var renew = false
    private let pictures = DispatchQueue(label: "info.schmoldt.quickdesk.pictures", qos: .userInteractive)
    private var busy = false
    /// The last picture of the screen, and whether it (or a key picture of it) still has to go out: ReplayKit only sends pictures while the screen changes, so the
    /// first one of a session that was moved here, and the last one before the screen stands still, have to come from here (`refresh`).
    private var latest: (buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation)?
    private var owed = false
    /// How often a picture that is owed is tried again.
    public static let refreshEvery: UInt64 = 200_000_000
    private let converter = FrameConverter()
    private var encoder: H264Encoder?
    private var tiles = TileEncoder()
    public private(set) var handshake: DeskHandshake!

    /// The state changed (phase, id, question, viewer): the extension writes the status for the app.
    public var changed: (@Sendable (HostStatus) -> Void)?

    public init(config: HostConfig, role: Role = .broadcast, confirm: @escaping @Sendable (DeskQuestion) async -> Bool, session: URLSession = .shared) {
        self.config = config
        self.role = role
        api = DeskServerAPI(server: config.target.server, session: session)
        screen = config.screen
        registration = config.registration
        handshake = DeskHandshake(password: config.password, send: { [weak self] frame in await self?.send(frame) }, confirm: confirm)
        handshake.changed = { [weak self] in self?.report() }
    }

    public var status: HostStatus {
        let state = handshake.state
        return lock.withLock {
            HostStatus(phase: phase, problem: problem, deskId: registration?.deskId, registration: registration, question: state.step == .asking ? state.question : nil,
                       viewer: state.step == .accepted ? state.viewer : nil, since: state.step == .accepted ? since : nil)
        }
    }

    func report() {
        let accepted = handshake.acceptedSession != nil
        lock.withLock {
            if accepted && since == nil { since = Date() }
            if !accepted { since = nil }
        }
        changed?(status)
    }

    private func set(_ phase: HostStatus.Phase, _ problem: String? = nil) {
        lock.withLock {
            self.phase = phase
            self.problem = problem
        }
        report()
    }

    // ---- the connection ----

    /// Runs until the task is cancelled, or the server turns this host away for good (phase failed).
    public func run() async {
        var pause: UInt64 = 1
        while !Task.isCancelled {
            if let mayConnect, !mayConnect() { break }
            if lock.withLock({ registration == nil }) {
                set(.starting)
                do {
                    let (registered, _) = try await api.register(name: config.deviceName, version: config.version, device: config.device,
                                                                target: config.target, pcKey: config.pcKey)
                    lock.withLock { registration = registered }
                    report()
                } catch RegistrationError.refused(let word) {
                    set(.failed, word)
                    return
                } catch RegistrationError.retry(let word) {
                    set(.reconnecting, word)
                    try? await Task.sleep(nanoseconds: pause * 1_000_000_000)
                    pause = min(15, pause * 2)
                    continue
                } catch {
                    set(.reconnecting, "unreachable")
                    try? await Task.sleep(nanoseconds: pause * 1_000_000_000)
                    pause = min(15, pause * 2)
                    continue
                }
            }
            guard let token = lock.withLock({ registration?.attachToken }) else { continue }
            if let mayConnect, !mayConnect() { break }
            let socket = HostSocket()
            do {
                try await socket.connect(api.attachURL, token: token)
            } catch HostSocketError.forgotten {
                lock.withLock { registration = nil }
                continue
            } catch {
                set(.reconnecting, "unreachable")
                try? await Task.sleep(nanoseconds: pause * 1_000_000_000)
                pause = min(15, pause * 2)
                continue
            }
            pause = 1
            lock.withLock { self.socket = socket }
            do {
                try await socket.send(hello())
            } catch {
                lock.withLock { self.socket = nil }
                continue
            }
            set(.online)
            await serve(socket)
            lock.withLock {
                self.socket = nil
                stream = nil
            }
            handshake.bye(nil)
            socket.close()
            if Task.isCancelled { break }
            set(.reconnecting)
            try? await Task.sleep(nanoseconds: pause * 1_000_000_000)
        }
        set(.stopped)
    }

    private func serve(_ socket: HostSocket) async {
        let pinger = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: QuickDeskHost.pingEvery * 1_000_000_000)
                if Task.isCancelled { break }
                if !(await socket.ping()) { socket.close(); break }
            }
        }
        let refresher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: QuickDeskHost.refreshEvery)
                self?.refresh()
            }
        }
        defer { pinger.cancel(); refresher.cancel() }
        await withTaskCancellationHandler {
            while let frame = await socket.receive() {
                await handle(frame)
            }
        } onCancel: {
            socket.close()
        }
    }

    /// The version as the server's log shows it: which of the two hosts it is, and the build ("0.1.0-broadcast.20261221.1741").
    private var versionText: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return config.version + (role == .app ? "-app" : "-broadcast") + (build.map { "." + $0 } ?? "")
    }

    func hello() -> AgentFrame {
        .event("hello", [
            "protocol": AgentWire.protocolVersion, "version": versionText, "name": config.deviceName, "machine": config.deviceName, "user": "",
            "os": DeskHostInfo.systemDescription, "platform": DeskHostInfo.platform, "autoUpdate": false, "canUpdate": false,
            "plugins": [["id": "screen", "kind": "screen", "title": "Bildschirm", "microphone": false, "gamepad": false]],
            "deskFeatures": QuickDeskHost.deskFeatures,
        ])
    }

    func send(_ frame: AgentFrame) async {
        guard let socket = lock.withLock({ self.socket }) else { return }
        try? await socket.send(frame)
    }

    func handle(_ frame: AgentFrame) async {
        if frame.op == "desk.handover" {
            await adopt(frame)
            return
        }
        if frame.op.hasPrefix("desk.") {
            await handshake.handle(frame)
            if frame.op == "desk.bye", let session = frame.text("session") {
                lock.withLock { if stream?.session == session { stream = nil } }
            }
            return
        }
        if frame.kind == "req" {
            await answer(frame)
            return
        }
        guard frame.op.hasPrefix("screen."), let session = frame.text("session") else { return }
        let current = lock.withLock { stream?.session == session ? stream : nil }
        guard let current else { return }
        if current.handle(frame) { lock.withLock { encoder = nil; tiles = TileEncoder() } }
        if frame.op == "screen.close" { lock.withLock { if stream === current { stream = nil } } }
    }

    private func answer(_ request: AgentFrame) async {
        guard request.op == "screen.open", let session = request.text("session"), session == handshake.acceptedSession else {
            await send(AgentFrame(id: request.id, kind: "res", op: request.op, error: request.op == "screen.open" ? "Die Sitzung ist nicht zugelassen." : "Das bietet dieses Gerät nicht an."))
            return
        }
        let stream = ScreenStream(open: request)
        let size = lock.withLock { () -> PixelSize in
            self.stream = stream
            encoder = nil
            tiles = TileEncoder()
            return screen
        }
        await send(AgentFrame(id: request.id, kind: "res", op: "screen.open", data: stream.ready(screen: size, name: config.deviceName)))
        await send(stream.features)
    }

    /// desk.handover (Matgate step 17 B): a session the person allowed on the other host of this device moved to this socket. It is accepted here as it was there; when the
    /// viewer's screen was open, this host sends its pictures for that screen.open (the first one announces the monitor and is a key picture).
    func adopt(_ frame: AgentFrame) async {
        guard let session = frame.text("session"), DeskHandshake.isSession(session) else { return }
        handshake.adopt(session: session, viewer: frame.text("viewer") ?? "?")
        guard let screen = frame.data?["screen"] as? [String: Any] else { return }
        var open = screen
        open["session"] = session
        let stream = ScreenStream(open: AgentFrame(kind: "req", op: "screen.open", data: open))
        lock.withLock {
            self.stream = stream
            encoder = nil
            tiles = TileEncoder()
        }
        await send(stream.features)
    }

    // ---- the picture ----

    /// A picture of the screen (ReplayKit's video sample). Dropped while nobody watches, while the one before is still being made, and when the rate or the viewer's
    /// answers say so.
    public func submit(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) {
        lock.withLock {
            latest = (buffer, orientation)
            owed = true
        }
        offer(buffer, orientation: orientation)
    }

    /// The last picture once more when it is still owed: it came before the session was here, the rate or the viewer's answers held it back, or a key picture is asked
    /// for while the screen stands still.
    func refresh() {
        let again: (buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation)? = lock.withLock {
            guard let latest, let stream, !stream.closed, owed || stream.owesKey else { return nil }
            return latest
        }
        if let again { offer(again.buffer, orientation: again.orientation) }
    }

    private func offer(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) {
        let upright = FrameConverter.upright(buffer, orientation: orientation)
        // taken under the lock as a whole: the screen's pictures and `refresh` come from different threads
        let taken: (stream: ScreenStream, key: Bool)? = lock.withLock {
            screen = upright
            guard !busy, let stream = self.stream, !stream.closed else { return nil }
            let (take, key) = stream.mayTake()
            guard take else { return nil }
            busy = true
            if latest?.buffer === buffer { owed = false }
            return (stream, key)
        }
        guard let (stream, key) = taken else { return }
        pictures.async { [weak self] in
            guard let self else { return }
            self.make(buffer, orientation: orientation, upright: upright, stream: stream, key: key)
        }
    }

    private func make(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, upright: PixelSize, stream: ScreenStream, key: Bool) {
        let video = stream.videoSize(for: upright)
        let done: @Sendable ([AgentFrame]) -> Void = { [weak self] frames in
            guard let self else { return }
            Task {
                for frame in frames { await self.send(frame) }
                self.lock.withLock { self.busy = false }
            }
        }
        var frames: [AgentFrame] = []
        if let monitor = stream.announce(screen: upright, video: video, name: config.deviceName) {
            frames.append(monitor)
            lock.withLock { encoder = nil; tiles = TileEncoder() }
        }
        let forceKey = key || !frames.isEmpty
        if stream.picture == "tiles" {
            guard let bgra = converter.convert(buffer, orientation: orientation, to: video, format: kCVPixelFormatType_32BGRA) else { stream.dropped(); done(frames); return }
            let encoder = lock.withLock { tiles }
            let made = encoder.tiles(bgra, key: forceKey)
            if !made.tiles.isEmpty { frames += stream.tiles(made.tiles, key: made.key, size: video) }
            done(frames)
            return
        }
        guard let nv12 = converter.convert(buffer, orientation: orientation, to: video, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) else { stream.dropped(); done(frames); return }
        let encoder: H264Encoder? = lock.withLock {
            if self.encoder?.size != video { self.encoder = H264Encoder(size: video, bitrate: stream.bitrate(for: video), framesPerSecond: stream.framesPerSecond) }
            return self.encoder
        }
        guard let encoder else { stream.dropped(); done(frames); return }
        encoder.encode(nv12, key: forceKey) { unit, isKey in
            if let unit, unit.count < AgentWire.maxMessageBytes - 4096 {
                frames.append(stream.video(unit, key: isKey, size: video))
            } else {
                stream.dropped()
            }
            done(frames)
        }
    }

    /// The person ends the session (the red bar's "Beenden"): the viewer is told, the host stays online for the next one.
    public func endSession() async {
        guard let stream = lock.withLock({ self.stream }) else {
            if let session = handshake.state.session { await send(.event("desk.denied", ["session": session, "reason": "declined"])) }
            handshake.bye(nil)
            return
        }
        await send(stream.ended())
        lock.withLock { self.stream = nil }
        handshake.bye(nil)
    }

    public func renewPassword() {
        handshake.renewPassword()
        lock.withLock { config.password = handshake.password }
    }
}

extension DeskHostInfo {
    public static var platform: String {
        #if os(iOS)
        return "ios-arm64"
        #else
        return "osx-arm64"
        #endif
    }

    public static var systemDescription: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        #if os(iOS)
        return "iOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        #else
        return "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        #endif
    }
}
