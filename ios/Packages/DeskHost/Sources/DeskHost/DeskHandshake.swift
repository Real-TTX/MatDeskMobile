import Foundation

/// What the person on the phone is asked (Mat.Agent DeskRequest): who, through which server, whether the supporter's own invitation brought them.
public struct DeskQuestion: Codable, Equatable, Sendable {
    public var session: String
    public var viewer: String
    public var server: String
    public var invited: Bool
    public var askedAt: Date

    public init(session: String, viewer: String, server: String, invited: Bool, askedAt: Date) {
        self.session = session
        self.viewer = viewer
        self.server = server
        self.invited = invited
        self.askedAt = askedAt
    }
}

/// The handshake between a viewer and this host (a port of Mat.Agent `Desk/DeskHandshake.cs`, reduced to a host that can only be watched): the password (six characters
/// made here, three tries, then 30 seconds closed), the question to the person (default: no), and one session at a time. Every session is "view": the host says so in
/// `desk.accepted`, and a request for control is answered "unsupported" (the server answers it itself for a "viewonly" host; this is the second guard).
public final class DeskHandshake: @unchecked Sendable {
    public enum Step: Equatable, Sendable { case idle, password, asking, accepted }

    public static let passwordAlphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
    public static let passwordLength = 6
    public static let tries = 3
    public static let lockTime: TimeInterval = 30
    /// How long the person has to answer; the server gives up after three minutes.
    public static let answerTime: TimeInterval = 170

    private let lock = NSLock()
    private let send: @Sendable (AgentFrame) async -> Void
    private let confirm: @Sendable (DeskQuestion) async -> Bool
    private let clock: @Sendable () -> Date

    public private(set) var password: String
    private var session: String?
    private var step: Step = .idle
    private var wrong = 0
    private var lockedUntil: Date?
    private var question: DeskQuestion?
    private var acceptedViewer: String?

    /// Called whenever the session, the step or the question changes (the extension tells the app).
    public var changed: (@Sendable () -> Void)?

    public init(password: String? = nil,
                send: @escaping @Sendable (AgentFrame) async -> Void,
                confirm: @escaping @Sendable (DeskQuestion) async -> Bool,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.password = password ?? DeskHandshake.newPassword()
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
        case "desk.bye": bye(frame.text("session"))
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
            if let until = lockedUntil, until > now { return .locked }
            // An anonymous viewer: this host does not say it takes them ("anonymous" is not in its hello) - refused without asking.
            if frame.bool("anonymous") { return .declined }
            session = id
            wrong = 0
            let viewer = QuickDeskTarget.cleanName(frame.text("viewer")) ?? "?"
            let server = QuickDeskTarget.cleanName(frame.text("server")) ?? ""
            let asked = DeskQuestion(session: id, viewer: viewer, server: server, invited: frame.bool("inviteOwner"), askedAt: now)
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
            await ask(asked)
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
            await ask(asked)
        }
    }

    private func ask(_ asked: DeskQuestion) async {
        let allowed = await confirm(asked)
        let still: Bool = lock.withLock {
            guard session == asked.session, step == .asking else { return false }
            if allowed {
                step = .accepted
                acceptedViewer = asked.viewer
                question = nil
            } else {
                clearLocked()
            }
            return true
        }
        guard still else { return }
        changed?()
        if allowed {
            await send(.event("desk.accepted", ["session": asked.session, "mode": "view"]))
        } else {
            await send(.event("desk.denied", ["session": asked.session, "reason": "declined"]))
        }
    }

    /// desk.handover (Matgate step 17 B): the session was accepted on the other host of this device (the app) and moved here - accepted without asking again (the
    /// server sends it only to the socket of this registration, and only for a session the person allowed).
    public func adopt(session id: String, viewer: String) {
        guard DeskHandshake.isSession(id) else { return }
        lock.withLock {
            session = id
            step = .accepted
            question = nil
            wrong = 0
            acceptedViewer = QuickDeskTarget.cleanName(viewer) ?? "?"
        }
        changed?()
    }

    /// The viewer is gone (desk.bye), or the connection broke (nil: every session).
    public func bye(_ id: String?) {
        let was: Bool = lock.withLock {
            guard session != nil, id == nil || session == id else { return false }
            clearLocked()
            return true
        }
        if was { changed?() }
    }

    /// A new password (the one before opens nothing any more).
    public func renewPassword() {
        lock.withLock { password = DeskHandshake.newPassword() }
        changed?()
    }

    private func clearLocked() {
        session = nil
        step = .idle
        question = nil
        acceptedViewer = nil
        wrong = 0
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
