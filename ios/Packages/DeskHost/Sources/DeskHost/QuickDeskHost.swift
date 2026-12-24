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
/// ends the session instead; then the approval the app kept (Bridge.approval) lets the extension take the supporter's next connection - one - without a second question.
/// What the server moves is only taken over when the person allowed exactly this session (DeskHandshake.adopt); else the host answers that it is over.
public final class QuickDeskHost: @unchecked Sendable {
    public enum Role: Sendable { case app, broadcast }

    public let role: Role
    /// Asked before every connection attempt: false ends run() (the app's host, once the broadcast's host is there).
    public var mayConnect: (@Sendable () -> Bool)?
    /// What the hello says this host can do (docs/HOST-WIRE.md › 5): a word more or less here changes what the server does with it.
    public static let deskFeatures = ["viewmode", "viewonly", "handover", "text"]
    public static let pingEvery: UInt64 = 20
    /// The longest pause between two attempts to connect, in seconds.
    public static let longestPause: UInt64 = 15
    /// `problem` of a host that failed because something else than a desk server answers at the address.
    public static let noDeskServer = "no_desk_server"
    /// `problem` while nothing answers at the address.
    public static let unreachable = "unreachable"
    /// `problem` while something answers at the address, but no secure connection comes about (RegistrationError.notSecure).
    public static let notSecure = "not_secure"

    /// A new text of the supporter is there (Bridge.texts): the one who sent it. Called on any thread.
    public var textCame: (@Sendable (String) -> Void)?

    private let config: HostConfig
    private let bridge: Bridge?
    private let api: DeskServerAPI
    private let lock = NSLock()
    private var socket: HostSocket?
    private var stream: ScreenStream?
    /// What the viewer of this session last asked to see. It outlives a broken connection: the server brings the session back with the screen.open it began with
    /// (DeskRelay.cs keeps that one), and a supporter who had chosen "low" for a slow line got the full picture again.
    private var wish: (session: String, open: [String: Any])?
    /// The person's last text (`say`), and the ids of the supporter's texts of this session that are on the page already.
    private var sent: SentText?
    private var shown: (session: String, ids: Set<String>) = ("", [])
    private var screen: PixelSize
    private var registration: QuickRegistration?
    private var phase: HostStatus.Phase = .starting
    private var problem: String?
    private var since: Date?
    /// The words to the viewer that are on their way, whoever said them: the end of the sharing waits for them (`endSharing`).
    private var words = DispatchGroup()
    /// Makes the pictures, one at a time. `converter`, `encoder` and `tiles` belong to it: an encoder that goes waits for its pictures under way, so it must not go under
    /// `lock` or in its own callback. Who wants new ones says so (`anew`), the next picture makes them.
    private let pictures = DispatchQueue(label: "info.schmoldt.quickdesk.pictures", qos: .userInteractive)
    private var anew = false
    private var busy = false
    /// The last picture of the screen, and whether it (or a key picture of it) still has to go out: ReplayKit only sends pictures while the screen changes, so the
    /// first one of a session that was moved here, and the last one before the screen stands still, have to come from here (`refresh`).
    private var latest: (buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation)?
    private var owed = false
    /// How often a picture that is owed is tried again.
    public static let refreshEvery: UInt64 = 200_000_000
    /// How often a running session looks whether it is still allowed (DeskHandshake.hold).
    public static let holdEvery: UInt64 = 2_000_000_000
    private let converter = FrameConverter()
    private var encoder: VideoEncoder?
    private var tiles = TileEncoder()
    public private(set) var handshake: DeskHandshake!

    /// The state changed (phase, id, question, viewer): the extension writes the status for the app.
    public var changed: (@Sendable (HostStatus) -> Void)?

    /// Tests: takes the frames instead of the socket.
    var outlet: (@Sendable (AgentFrame) async -> Void)?
    /// Tests: the sockets, the waiting between two attempts (in seconds), and the encoders (size, bits and pictures a second).
    var makeSocket: @Sendable () -> HostSocket = { HostSocket() }
    var wait: @Sendable (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0 * 1_000_000_000) }
    var makeEncoder: @Sendable (PixelSize, Int, Double) -> VideoEncoder? = { H264Encoder(size: $0, bitrate: $1, framesPerSecond: $2) }

    /// `bridge`: where the person's yes is remembered (Bridge.allowed), shared by the two hosts; without it no session is ever taken over.
    public init(config: HostConfig, role: Role = .broadcast, bridge: Bridge? = nil, confirm: @escaping @Sendable (DeskQuestion) async -> Bool,
                session: URLSession = .shared) {
        self.config = config
        self.bridge = bridge
        self.role = role
        api = DeskServerAPI(server: config.target.server, session: session)
        screen = config.screen
        registration = config.registration
        handshake = DeskHandshake(password: config.password, address: config.target.server.host, bridge: bridge,
                                  send: { [weak self] frame in await self?.tell(frame) }, confirm: confirm)
        handshake.changed = { [weak self] in self?.report() }
    }

    public var status: HostStatus {
        let state = handshake.state, takesText = handshake.textSession != nil
        return lock.withLock {
            HostStatus(phase: phase, problem: problem, deskId: registration?.deskId, registration: registration, question: state.step == .asking ? state.question : nil,
                       viewer: state.step == .accepted ? state.viewer : nil, since: state.step == .accepted ? since : nil,
                       takesText: takesText ? true : nil, sent: sent)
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

    /// Runs until the task is cancelled, or the server turns this host away for good (phase failed). Between two attempts it waits 1, 2, 4 … 15 seconds, and from 1 again
    /// once a connection was made.
    public func run() async {
        var pause: UInt64 = 1
        // a server that took this device before is a desk server: what answers there now stands in for it (a proxy while it starts again)
        var isKnown = lock.withLock { registration != nil }
        while !Task.isCancelled {
            if let mayConnect, !mayConnect() { break }
            var isNew = false
            if lock.withLock({ registration == nil }) {
                do {
                    // first who is there: the name of this device and the invitation are only for a desk server
                    if !isKnown { _ = try await api.info() }
                    let (registered, _) = try await api.register(name: config.deviceName, version: config.version, device: config.device,
                                                                target: config.target, pcKey: config.pcKey)
                    lock.withLock { registration = registered }
                    isKnown = true
                    isNew = true
                    report()
                } catch {
                    if Task.isCancelled { break }
                    switch error {
                    case RegistrationError.refused(let word):
                        set(.failed, word)
                        return
                    case RegistrationError.noDeskServer where !isKnown:
                        set(.failed, QuickDeskHost.noDeskServer)
                        return
                    case RegistrationError.retry(let word): set(.reconnecting, word)
                    default: set(.reconnecting, QuickDeskHost.problem(of: error))
                    }
                    await rest(&pause)
                    continue
                }
            }
            guard let token = lock.withLock({ registration?.attachToken }) else { continue }
            if let mayConnect, !mayConnect() { break }
            let socket = makeSocket()
            var failure: Error?
            do {
                try await socket.connect(api.attachURL, token: token)
                lock.withLock { self.socket = socket }
                try await socket.send(hello())
                pause = 1
                set(.online)
                await serve(socket)
            } catch {
                failure = error
            }
            // however it went: the socket goes, and with it its URLSession
            lock.withLock {
                self.socket = nil
                stream = nil
            }
            handshake.bye(nil)
            socket.close()
            if Task.isCancelled { break }
            if failure as? HostSocketError == .forgotten {
                // the id ran out, or the server started again: a new one at once - but a server that does not know the token it just gave out is not asked without a pause
                lock.withLock { registration = nil }
                if !isNew { continue }
            }
            set(.reconnecting, failure.map { QuickDeskHost.problem(of: $0) })
            await rest(&pause)
        }
        set(.stopped)
    }

    /// Why no connection came about, as `problem` says it. Both can pass by themselves (a certificate gets renewed), so this host goes on trying.
    private static func problem(of failure: Error) -> String { RegistrationError.of(failure) == .notSecure ? notSecure : unreachable }

    private func rest(_ pause: inout UInt64) async {
        await wait(pause)
        pause = min(QuickDeskHost.longestPause, pause * 2)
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
        let holder = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: QuickDeskHost.holdEvery)
                if !Task.isCancelled { await self?.hold() }
            }
        }
        defer { pinger.cancel(); refresher.cancel(); holder.cancel() }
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
        if let outlet { await outlet(frame); return }
        guard let socket = lock.withLock({ self.socket }) else { return }
        try? await socket.send(frame)
    }

    /// `send` for a word the viewer has to hear: the end of the sharing waits until it is out (`endSharing`).
    private func tell(_ word: AgentFrame) async {
        let way = underWay()
        await send(word)
        way.leave()
    }

    /// A word begins its way; whoever says it leaves the group once it is out. Entered before the session goes, else the end found neither the session nor the word.
    private func underWay() -> DispatchGroup {
        lock.withLock {
            words.enter()
            return words
        }
    }

    func handle(_ frame: AgentFrame) async {
        if frame.op == "desk.handover" {
            await adopt(frame)
            return
        }
        if frame.op == "desk.text" {
            await take(frame)
            return
        }
        if frame.op == "desk.textState" {
            heard(frame)
            return
        }
        if frame.op.hasPrefix("desk.") {
            await handshake.handle(frame)
            if frame.op == "desk.bye", let session = frame.text("session") { closeStream(of: session) }
            return
        }
        if frame.kind == "req" {
            await answer(frame)
            return
        }
        guard frame.op.hasPrefix("screen."), let session = frame.text("session") else { return }
        let current = lock.withLock { stream?.session == session ? stream : nil }
        guard let current else { return }
        if current.handle(frame) {
            lock.withLock {
                anew = true
                wish = (session, current.wish)
            }
        }
        if frame.op == "screen.close" { lock.withLock { if stream === current { stream = nil } } }
    }

    private func answer(_ request: AgentFrame) async {
        guard request.op == "screen.open" else {
            await send(AgentFrame(id: request.id, kind: "res", op: request.op, error: "Das bietet dieses Gerät nicht an."))
            return
        }
        let stream = ScreenStream(open: request)
        guard let size = begin(stream) else {
            await send(AgentFrame(id: request.id, kind: "res", op: "screen.open", error: "Die Sitzung ist nicht zugelassen."))
            return
        }
        await send(AgentFrame(id: request.id, kind: "res", op: "screen.open", data: stream.ready(screen: size, name: config.deviceName)))
        await send(stream.features)
    }

    /// desk.handover (Matgate step 17 B): a session the person allowed on the other host of this device, or on this one before its connection broke, moved to this socket.
    /// It is accepted here as it was there; when the viewer's screen was open, this host sends its pictures for that screen.open (the first one announces the monitor and is
    /// a key picture) - with what the viewer chose since, as far as this host heard of it. A session the person did not allow, or ended meanwhile, is not taken over,
    /// whatever the server says: its viewer hears that it is over (the first word may have been lost with the connection).
    func adopt(_ frame: AgentFrame) async {
        guard let session = frame.text("session"), DeskHandshake.isSession(session) else { return }
        guard handshake.adopt(session: session, takesText: frame.bool("text")) else {
            await tell(ScreenStream.ended(session: session))
            return
        }
        guard let screen = frame.data?["screen"] as? [String: Any] else { return }
        var open = screen
        open["session"] = session
        if let wish = lock.withLock({ self.wish }), wish.session == session { open.merge(wish.open) { _, last in last } }
        let stream = ScreenStream(open: AgentFrame(kind: "req", op: "screen.open", data: open))
        guard begin(stream) != nil else { return }
        await send(stream.features)
    }

    /// The pictures go to this stream from now on. Returns the size of the screen, or nil when its session is not the accepted one (the person ended it a moment ago).
    private func begin(_ stream: ScreenStream) -> PixelSize? {
        lock.withLock {
            guard stream.session == handshake.acceptedSession else { return nil }
            self.stream = stream
            wish = (stream.session, stream.wish)
            anew = true
            return screen
        }
    }

    // ---- texts (Matgate step 17 C) ----

    /// desk.text: the supporter sends a text. It is kept for the page (Bridge.keep), and the answer says so; one that comes again because the answer was lost is shown once.
    /// Nothing reaches the clipboard here: that takes the person's tap on "Copy".
    private func take(_ frame: AgentFrame) async {
        guard let session = frame.text("session"), let id = frame.text("id"), SessionText.isId(id), let viewer = handshake.state.viewer, session == handshake.acceptedSession
        else { return }
        let text = SessionText.clean(frame.text("text") ?? "")
        if let reason = bridge == nil ? SessionText.unsupported : SessionText.refusal(text) {
            await send(.event("desk.textState", ["session": session, "id": id, "state": "refused", "reason": reason]))
            return
        }
        let isNew = lock.withLock {
            if shown.session != session { shown = (session, []) }
            return !shown.ids.contains(id)
        }
        if isNew {
            // could not be kept: no answer, so the supporter hears that it did not arrive
            guard bridge?.keep(SessionText(id: id, text: text, session: session, viewer: viewer)) == true else { return }
            lock.withLock { _ = shown.ids.insert(id) }
        }
        await send(.event("desk.textState", ["session": session, "id": id, "state": "received"]))
        guard isNew else { return }
        textCame?(viewer)
        report()
    }

    /// desk.textState: what became of the person's last text.
    private func heard(_ frame: AgentFrame) {
        guard let session = frame.text("session"), session == handshake.acceptedSession, let id = frame.text("id") else { return }
        let isMine = lock.withLock {
            guard sent?.id == id else { return false }
            sent = frame.text("state") == "received" ? SentText(id: id, state: .received) : SentText(id: id, state: .refused, reason: frame.text("reason"))
            return true
        }
        if isMine { report() }
    }

    /// The person sends the supporter a text; `status.sent` says what becomes of it. Only to the supporter it was written for: by the time it gets here, another one can be there.
    public func say(_ text: SessionText) {
        let clean = SessionText.clean(text.text)
        let session = handshake.textSession.flatMap { $0.viewer == text.viewer ? $0.session : nil }
        let refusal = session == nil ? SessionText.notAccepted : SessionText.refusal(clean)
        lock.withLock { sent = SentText(id: text.id, state: refusal == nil ? .underWay : .refused, reason: refusal) }
        report()
        guard let session, refusal == nil else { return }
        Task { await tell(.event("desk.text", ["session": session, "id": text.id, "text": clean])) }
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

    /// Whether a picture of this stream may leave the device now: asked before it is made, and again before every frame goes out.
    private func shows(_ stream: ScreenStream) -> Bool { !stream.closed && stream.session == handshake.acceptedSession }

    private func offer(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) {
        let upright = FrameConverter.upright(buffer, orientation: orientation)
        // taken under the lock as a whole: the screen's pictures and `refresh` come from different threads
        let taken: (stream: ScreenStream, key: Bool, anew: Bool)? = lock.withLock {
            screen = upright
            guard !busy, let stream = self.stream, shows(stream) else { return nil }
            let (take, key) = stream.mayTake()
            guard take else { return nil }
            busy = true
            if latest?.buffer === buffer { owed = false }
            defer { anew = false }
            return (stream, key, anew)
        }
        guard let (stream, key, anew) = taken else { return }
        pictures.async { [weak self] in
            guard let self else { return }
            if anew { self.dropEncoders() }
            self.make(buffer, orientation: orientation, upright: upright, stream: stream, key: key)
        }
    }

    private func dropEncoders() {
        encoder = nil
        tiles = TileEncoder()
    }

    private func make(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, upright: PixelSize, stream: ScreenStream, key: Bool) {
        let video = stream.videoSize(for: upright)
        var first: [AgentFrame] = []
        if let monitor = stream.announce(screen: upright, video: video, name: config.deviceName) {
            first = [monitor]
            dropEncoders()
        }
        let forceKey = key || !first.isEmpty
        let isTiles = stream.picture == "tiles"
        guard let picture = converter.convert(buffer, orientation: orientation, to: video,
                                              format: isTiles ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) else {
            failed(stream, after: first)
            return
        }
        if isTiles {
            let made = tiles.tiles(picture, key: forceKey)
            finish(stream, first + stream.works() + (made.tiles.isEmpty ? [] : stream.tiles(made.tiles, key: made.key, size: video)))
            return
        }
        if encoder?.size != video { encoder = makeEncoder(video, stream.bitrate(for: video), stream.framesPerSecond) }
        guard let encoder else { failed(stream, after: first); return }
        encoder.encode(picture, key: forceKey) { [weak self, pictures, first] result in
            // on the encoder's thread: only handed on, so that neither the encoder nor this host goes here
            pictures.async { [weak self] in self?.encoded(result, size: video, stream: stream, after: first) }
        }
    }

    private func encoded(_ result: EncodedPicture, size: PixelSize, stream: ScreenStream, after first: [AgentFrame]) {
        switch result {
        case .picture(let unit, let key) where unit.count < AgentWire.maxMessageBytes - 4096:
            finish(stream, first + stream.works() + [stream.video(unit, key: key, size: size)])
        case .picture, .dropped:
            stream.dropped()
            finish(stream, first)
        case .failed:
            failed(stream, after: first)
        }
    }

    /// VideoToolbox could not make this picture. It does not heal by itself: the next one gets a new encoder - a moment later, else a broken one would be made anew with
    /// every picture of a moving screen. When it lasts, the viewer hears why nothing moves.
    private func failed(_ stream: ScreenStream, after first: [AgentFrame]) {
        dropEncoders()
        finish(stream, first + stream.failed(), rests: true)
    }

    /// The frames of a picture go out one after the other; then the next one may be made.
    private func finish(_ stream: ScreenStream, _ frames: [AgentFrame], rests: Bool = false) {
        Task {
            for frame in frames where shows(stream) { await send(frame) }
            if rests { try? await Task.sleep(nanoseconds: QuickDeskHost.refreshEvery) }
            lock.withLock { busy = false }
        }
    }

    /// The person ends the session (the red bar's "Beenden"); the host stays online for the next one. At once: the permission, the picture and the bar are gone before the
    /// viewer is told, because that word can hang on a dead connection or get lost with it. If the server then brings the session back, `adopt` says it again.
    public func endSession() {
        let way = underWay()
        guard let word = lastWord() else { way.leave(); return }
        Task {
            await send(word)
            way.leave()
        }
    }

    /// The sharing ends, and the connection with it (SampleHandler.stop): as `endSession`, but the word goes out before the caller closes the socket. Else the server only saw
    /// a connection that broke, and told the supporter so. That holds for every word on its way, whoever said it: `hold` finds the end in the app at any moment, and the
    /// person can tap "End" or "Decline" right before. It waits for at most `patience`: a dead connection must not hold up the end.
    public func endSharing(within patience: TimeInterval = 1) {
        endSession()
        let way = lock.withLock { words }
        // what hangs on a dead connection is not waited for once more
        if way.wait(timeout: .now() + patience) == .timedOut { lock.withLock { words = DispatchGroup() } }
    }

    /// Nobody may watch any more, and the picture is gone. Returns what the viewer has to hear; nil: nobody was there.
    private func lastWord() -> AgentFrame? {
        guard let over = handshake.end() else { return nil }
        closeStream(of: over.session)
        return over.accepted ? ScreenStream.ended(session: over.session) : .event("desk.denied", ["session": over.session, "reason": "declined"])
    }

    /// The other way round (every `holdEvery` while connected): the session was ended in the app, and its knock did not come through here.
    func hold() async {
        let way = underWay()
        defer { way.leave() }
        guard let session = handshake.hold() else { return }
        closeStream(of: session)
        await send(ScreenStream.ended(session: session))
    }

    private func closeStream(of session: String) {
        lock.withLock {
            // also when the connection had broken before: then there is no stream any more
            if wish?.session == session { wish = nil }
            guard stream?.session == session else { return }
            stream?.close()
            stream = nil
        }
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
