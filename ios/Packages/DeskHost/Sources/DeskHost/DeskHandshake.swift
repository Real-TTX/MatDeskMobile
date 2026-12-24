import Foundation

/// What the person on the phone is asked (Mat.Agent DeskRequest): who, through which server, whether the supporter's own invitation brought them.
public struct DeskQuestion: Codable, Equatable, Sendable {
    public var session: String
    public var viewer: String
    /// The name the server gives itself.
    public var server: String
    /// The address the host that asks is connected to: this one the question names, not what the app would connect to next.
    public var address: String?
    public var invited: Bool
    public var askedAt: Date

    public init(session: String, viewer: String, server: String, address: String? = nil, invited: Bool, askedAt: Date) {
        self.session = session
        self.viewer = viewer
        self.server = server
        self.address = address
        self.invited = invited
        self.askedAt = askedAt
    }
}

/// The handshake between a viewer and this host (a port of Mat.Agent `Desk/DeskHandshake.cs`, reduced to a host that can only be watched): the password (six characters
/// made here, three tries, then 30 seconds closed), the question to the person (default: no), and one session at a time. Every session is "view": the host says so in
/// `desk.accepted`, and a request for control is answered "unsupported" (the server answers it itself for a "viewonly" host; this is the second guard).
///
/// Who may watch is decided here and nowhere else: by the person's yes for exactly this session. The bridge remembers it (Bridge.allowed) beyond a broken connection and
/// for the other host of this device; it changes together with the step, under the lock, so that "End" cannot cross with a yes that is just being written down.
public final class DeskHandshake: @unchecked Sendable {
    public enum Step: Equatable, Sendable { case idle, password, asking, accepted }

    public static let passwordAlphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
    public static let passwordLength = 6
    public static let tries = 3
    public static let lockTime: TimeInterval = 30
    /// How long a question waits here. The server gives up after three minutes, tells the supporter that nobody answered, and takes the question back (desk.bye). Only it can
    /// say that: this host's word is "declined", which the supporter took for a no. So this time is the longer one, for when the server's word does not come.
    public static let answerTime: TimeInterval = 200

    private let lock = NSLock()
    private let address: String?
    private let bridge: Bridge?
    private let send: @Sendable (AgentFrame) async -> Void
    private let confirm: @Sendable (DeskQuestion) async -> Bool
    private let clock: @Sendable () -> Date

    private let password: String
    private var session: String?
    private var step: Step = .idle
    private var wrong = 0
    private var lockedUntil: Date?
    private var question: DeskQuestion?
    private var acceptedViewer: String?
    /// The viewer of this session said that it takes texts (Matgate step 17 C).
    private var viewerTakesText = false
    private var asking: Task<Void, Never>?
    /// Counts the questions: an answer is for the one it was given to, not for a later one (which could even have the same session id).
    private var questions = 0

    /// Called whenever the session, the step or the question changes (the extension tells the app).
    public var changed: (@Sendable () -> Void)?

    /// `address`: the server's, for the question. `bridge`: where the yes is remembered; without it no session is ever taken over from the server.
    public init(password: String? = nil, address: String? = nil, bridge: Bridge? = nil,
                send: @escaping @Sendable (AgentFrame) async -> Void,
                confirm: @escaping @Sendable (DeskQuestion) async -> Bool,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.password = password ?? DeskHandshake.newPassword()
        self.address = address
        self.bridge = bridge
        self.send = send
        self.confirm = confirm
        self.clock = clock
    }

    public static func newPassword() -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<passwordLength).map { _ in passwordAlphabet.randomElement(using: &generator)! })
    }

    public var state: (session: String?, step: Step, viewer: String?, question: DeskQuestion?) {
        lock.withLock { (session, step, acceptedViewer ?? question?.viewer, question) }
    }

    /// The session the screen may be shown to (accepted), or nil.
    public var acceptedSession: String? { lock.withLock { step == .accepted ? session : nil } }

    /// The accepted session whose viewer takes texts, with that viewer; nil when there is none.
    public var textSession: (session: String, viewer: String)? {
        lock.withLock {
            guard step == .accepted, viewerTakesText, let session else { return nil }
            return (session, acceptedViewer ?? "?")
        }
    }

    public static func isSession(_ id: String?) -> Bool {
        guard let id, (8...64).contains(id.count) else { return false }
        return id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// A desk.* event from the server. Returns true when it was one of the handshake.
    @discardableResult
    public func handle(_ frame: AgentFrame) async -> Bool {
        switch frame.op {
        case "desk.hello": await hello(frame)
        case "desk.password": await passwordGiven(frame)
        case "desk.bye": if let session = frame.text("session") { bye(session) }
        case "desk.requestControl":
            if let session = frame.text("session"), session == acceptedSession {
                await send(.event("desk.mode", ["session": session, "mode": "view", "reason": "unsupported"]))
            }
        default: return false
        }
        return true
    }

    private func hello(_ frame: AgentFrame) async {
        guard let id = frame.text("session"), DeskHandshake.isSession(id) else { return }
        let now = clock()
        enum Answer { case ignore, busy, locked, declined, password, ask(DeskQuestion) }
        let answer: Answer = lock.withLock {
            if let session { return session == id ? .ignore : .busy }
            // with more left than it was given, the clock was set back meanwhile
            if let until = lockedUntil, until > now, until.timeIntervalSince(now) <= DeskHandshake.lockTime + 1 { return .locked }
            // An anonymous viewer: this host does not say it takes them ("anonymous" is not in its hello) - refused without asking.
            if frame.bool("anonymous") { return .declined }
            session = id
            wrong = 0
            viewerTakesText = frame.bool("text")
            let viewer = QuickDeskTarget.cleanName(frame.text("viewer")) ?? "?"
            let server = QuickDeskTarget.cleanName(frame.text("server")) ?? ""
            let asked = DeskQuestion(session: id, viewer: viewer, server: server, address: address, invited: frame.bool("inviteOwner"), askedAt: now)
            question = asked
            if asked.invited {
                step = .asking
                return .ask(asked)
            }
            step = .password
            return .password
        }
        switch answer {
        case .ignore: return
        case .busy: await send(.event("desk.denied", ["session": id, "reason": "busy"]))
        case .locked: await send(.event("desk.denied", ["session": id, "reason": "password"]))
        case .declined: await send(.event("desk.denied", ["session": id, "reason": "declined"]))
        case .password:
            changed?()
            await send(.event("desk.auth", ["session": id, "passwordRequired": true, "attemptsLeft": DeskHandshake.tries]))
        case .ask(let asked):
            changed?()
            ask(asked)
        }
    }

    private func passwordGiven(_ frame: AgentFrame) async {
        guard let id = frame.text("session"), let given = frame.text("password"), given.count <= 100 else { return }
        enum Answer { case ignore, again(Int), denied, ask(DeskQuestion) }
        let answer: Answer = lock.withLock {
            guard session == id, step == .password, let question else { return .ignore }
            if DeskHandshake.same(given, password) {
                step = .asking
                return .ask(question)
            }
            wrong += 1
            if wrong >= DeskHandshake.tries {
                lockedUntil = clock().addingTimeInterval(DeskHandshake.lockTime)
                clearLocked()
                return .denied
            }
            return .again(DeskHandshake.tries - wrong)
        }
        switch answer {
        case .ignore: return
        case .again(let left): await send(.event("desk.auth", ["session": id, "passwordRequired": true, "attemptsLeft": left]))
        case .denied:
            changed?()
            await send(.event("desk.denied", ["session": id, "reason": "password"]))
        case .ask(let asked):
            changed?()
            ask(asked)
        }
    }

    /// Asks the person on a task of its own, as the original does: the connection goes on reading meanwhile. A "bye" has to get through - it cancels the task, which takes
    /// the question back -, a second viewer hears "busy", and a broken connection is noticed.
    private func ask(_ question: DeskQuestion) {
        lock.withLock {
            // ended in this very moment
            guard session == question.session, step == .asking else { return }
            questions += 1
            let number = questions
            asking = Task { [weak self] in await self?.decide(question, number) }
        }
    }

    private func decide(_ asked: DeskQuestion, _ number: Int) async {
        let allowed = await confirm(asked)
        let counts: Bool = lock.withLock {
            // not when the viewer left, the connection broke or the person ended it while they thought about it
            guard number == questions, session == asked.session, step == .asking else {
                // too late: what the app wrote down with this yes opens nothing either
                if allowed { withdrawLocked(asked.viewer) }
                return false
            }
            if allowed {
                step = .accepted
                acceptedViewer = asked.viewer
                question = nil
                // before the viewer hears of it: from then on the server may move the session
                bridge?.allowed = AllowedSession(session: asked.session, viewer: asked.viewer, at: clock())
            } else {
                // the no is for this person, not only for this session: what a yes from before still allows them is over - else their next connection came in unasked
                if bridge?.allowed?.viewer == asked.viewer { bridge?.allowed = nil }
                withdrawLocked(asked.viewer)
                clearLocked()
            }
            return true
        }
        guard counts else { return }
        changed?()
        if allowed {
            await send(.event("desk.accepted", ["session": asked.session, "mode": "view"]))
        } else {
            await send(.event("desk.denied", ["session": asked.session, "reason": "declined"]))
        }
    }

    /// Tests: until the last question is decided or taken back.
    func settled() async {
        let last = lock.withLock { asking }
        await last?.value
    }

    /// desk.handover (Matgate step 17 B): the server says a session of this registration was accepted before, on the other host of this device or on this one before its
    /// connection broke, and moved here. It goes on without asking again only when the person allowed exactly this session on this device - the server's word alone opens
    /// nothing. False: not allowed (any more), and nothing changed.
    public func adopt(session id: String, takesText: Bool = false) -> Bool {
        let (adopted, open): (Bool, Task<Void, Never>?) = lock.withLock {
            guard DeskHandshake.isSession(id), let bridge, let allowed = bridge.allowed, allowed.covers(id, now: clock()) else { return (false, nil) }
            let open = clearLocked()
            session = id
            step = .accepted
            acceptedViewer = allowed.viewer
            viewerTakesText = takesText
            // a server that moves the session needs no second way in for its viewer
            bridge.approval = nil
            return (true, open)
        }
        open?.cancel()
        if adopted { changed?() }
        return adopted
    }

    /// The viewer is gone (desk.bye): what the person allowed is over with it - this session, and the viewer's next connection as well: whoever hung up while iOS counted down
    /// to the broadcast came in again without a question. Nil: the connection broke - nobody is there now, but what was allowed stays for a while (AllowedSession.lasts),
    /// because the server brings the session back with the next connection, or ends it when the broadcast's host takes over (HostApproval).
    public func bye(_ id: String?) {
        let (was, open): (Bool, Task<Void, Never>?) = lock.withLock {
            if let id { forgetLocked(id) }
            guard session != nil, id == nil || session == id else { return (false, nil) }
            return (true, clearLocked())
        }
        open?.cancel()
        if was { changed?() }
    }

    /// The person ends it ("Beenden"): nobody is allowed any more, neither now nor when the server brings the session back. Returns who has to hear of it.
    public func end() -> (session: String, accepted: Bool)? {
        let (over, open): ((session: String, accepted: Bool)?, Task<Void, Never>?) = lock.withLock {
            bridge?.revoke()
            let over = session.map { (session: $0, accepted: step == .accepted) }
            return (over, clearLocked())
        }
        open?.cancel()
        if over != nil { changed?() }
        return over
    }

    /// The viewer of this session hung up, perhaps after the connection had broken already: then only the bridge still knows them.
    private func forgetLocked(_ id: String) {
        let allowed = bridge?.allowed.flatMap { $0.session == id ? $0 : nil }
        let viewer = session == id ? acceptedViewer ?? question?.viewer : allowed?.viewer
        if allowed != nil { bridge?.allowed = nil }
        if let viewer { withdrawLocked(viewer) }
    }

    /// The next connection of this viewer is asked about.
    private func withdrawLocked(_ viewer: String) {
        if bridge?.approval?.viewer == viewer { bridge?.approval = nil }
    }

    /// Every few seconds while connected: keeps what the person allowed up to date while its session runs. When it is gone, the person ended the session on the other side
    /// (the app) and the knock did not come through here: it is over here too, and its id is returned.
    func hold() -> String? {
        let over: String? = lock.withLock {
            guard step == .accepted, let id = session, let bridge else { return nil }
            guard var allowed = bridge.allowed, allowed.session == id else {
                clearLocked()
                return id
            }
            let now = clock()
            if abs(now.timeIntervalSince(allowed.at)) >= AllowedSession.renewedEvery {
                allowed.at = now
                bridge.renew(allowed)
            }
            return nil
        }
        if over != nil { changed?() }
        return over
    }

    /// Nobody is there any more. Returns the question that is still open: the caller cancels it, after the lock.
    @discardableResult
    private func clearLocked() -> Task<Void, Never>? {
        let open = step == .asking ? asking : nil
        session = nil
        step = .idle
        question = nil
        acceptedViewer = nil
        viewerTakesText = false
        wrong = 0
        return open
    }

    /// Compared in constant time.
    static func same(_ left: String, _ right: String) -> Bool {
        let a = Array(left.utf8), b = Array(right.utf8)
        var difference = a.count ^ b.count
        for index in 0..<max(a.count, b.count) {
            difference |= Int((index < a.count ? a[index] : 0) ^ (index < b.count ? b[index] : 0))
        }
        return difference == 0
    }
}
