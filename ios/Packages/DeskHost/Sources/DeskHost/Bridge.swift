import Foundation

/// What the app hands the broadcast extension (written by the app before the person starts the broadcast): where to connect, the registration it already has, the
/// password it shows, and what the device is called. In the app group's folder `QuickDesk/`.
public struct HostConfig: Codable, Equatable, Sendable {
    public var target: QuickDeskTarget
    public var deviceName: String
    /// DeskDevices: "phone" or "tablet".
    public var device: String
    public var version: String
    public var password: String
    public var pcKey: String?
    public var registration: QuickRegistration?
    /// The screen in pixels, upright as the app saw it (the answer to screen.open before the first picture).
    public var screen: PixelSize
    public var written: Date

    public init(target: QuickDeskTarget, deviceName: String, device: String, version: String, password: String, pcKey: String?,
                registration: QuickRegistration?, screen: PixelSize, written: Date = Date()) {
        self.target = target
        self.deviceName = deviceName
        self.device = device
        self.version = version
        self.password = password
        self.pcKey = pcKey
        self.registration = registration
        self.screen = screen
        self.written = written
    }

    /// How long it counts (docs/CONCEPT.md › 3): address, password and token are for this use of QuickDesk, not for one weeks later.
    public static let lasts: TimeInterval = 12 * 3600

    /// Both sides ask this. iOS also starts the broadcast from the Control Centre, without the app: with what was written last week it would connect to last week's
    /// support, with a password nobody sees any more.
    public func isFresh(now: Date = Date()) -> Bool { abs(now.timeIntervalSince(written)) < HostConfig.lasts }
}

/// Where the host is, written by the extension while the broadcast runs (and once more when it ends); the app shows it.
public struct HostStatus: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case starting, online, reconnecting, failed, stopped }

    public var phase: Phase
    public var problem: String?
    public var deskId: String?
    public var registration: QuickRegistration?
    /// The open question to the person (the app shows it; default no).
    public var question: DeskQuestion?
    /// Who watches, since when (the red bar).
    public var viewer: String?
    public var since: Date?
    /// Whoever watches takes texts of the person (Matgate step 17 C). Nil: no.
    public var takesText: Bool?
    /// The person's last text, and whether it arrived.
    public var sent: SentText?
    /// Refreshed every few seconds while the extension lives: an older one means it was ended without a word (the system stopped the broadcast).
    public var heartbeat: Date

    public init(phase: Phase, problem: String? = nil, deskId: String? = nil, registration: QuickRegistration? = nil, question: DeskQuestion? = nil,
                viewer: String? = nil, since: Date? = nil, takesText: Bool? = nil, sent: SentText? = nil, heartbeat: Date = Date()) {
        self.phase = phase
        self.problem = problem
        self.deskId = deskId
        self.registration = registration
        self.question = question
        self.viewer = viewer
        self.since = since
        self.takesText = takesText
        self.sent = sent
        self.heartbeat = heartbeat
    }

    public static let heartbeatEvery: TimeInterval = 2
    /// A heartbeat of the future is none either: the broadcast ended without a word, and the clock was set back after that.
    public var isAlive: Bool { phase != .stopped && abs(Date().timeIntervalSince(heartbeat)) < HostStatus.heartbeatEvery * 4 }
}

/// Who holds the connection when the broadcast starts (docs/CONCEPT.md › 2, 4). The server moves an allowed session only while the app's socket is still open: the
/// broadcast's attach must REPLACE it. The app hung up as soon as the extension said it lives (before it was connected), the server ended the session, and the
/// extension came some 60 ms later to nothing - the supporter saw no picture and the session broke off (21.12.2026, desk.matcloud.info).
public enum HostTurn {
    /// The server closes the app's socket itself when the broadcast's host attaches. Only when it did not (the broadcast's host got another registration, say), the
    /// app lets go on its own: this long after the broadcast's host was first seen online.
    public static let patience: TimeInterval = 10

    /// Whether the app's host has to stop now. `onlineSince`: when the app first saw the broadcast's host online (nil: not yet).
    public static func appLetsGo(broadcast: HostStatus?, onlineSince: Date?, now: Date = Date()) -> Bool {
        guard let broadcast, broadcast.isAlive, broadcast.phase == .online, let onlineSince else { return false }
        // in either direction: with a clock that was set back both hosts held on to the connection until it had caught up
        return abs(now.timeIntervalSince(onlineSince)) >= patience
    }
}

/// The session the person said yes to, as this device remembers it (docs/CONCEPT.md › 2). Only with it a host takes over a session of which the server says that it was
/// accepted before (desk.handover): the server alone cannot have the screen shown. DeskHandshake writes it with the yes and deletes it when the session ends - not when
/// only the connection breaks: the server brings the session back with the next one.
public struct AllowedSession: Codable, Equatable, Sendable {
    public var session: String
    /// The name the person read in the question.
    public var viewer: String
    /// Renewed while the session runs.
    public var at: Date

    /// How long a session may be without a connection; after that the person is asked again.
    public static let lasts: TimeInterval = 2 * 60
    public static let renewedEvery: TimeInterval = 10

    public init(session: String, viewer: String, at: Date = Date()) {
        self.session = session
        self.viewer = viewer
        self.at = at
    }

    public func covers(_ id: String, now: Date = Date()) -> Bool {
        id == session && abs(now.timeIntervalSince(at)) < AllowedSession.lasts
    }
}

/// The person allowed a session in the app, before the screen was shared (docs/CONCEPT.md › 2), and the server ends it when the broadcast's host connects (one from before
/// step 17 B): that host accepts this viewer's next connection - one, `Bridge.takeApproval` - without asking again, until `until` (the password is still checked). Gone
/// when the session moved after all, with the supporter's bye (DeskHandshake), and when the person ends the session or stops sharing.
public struct HostApproval: Codable, Equatable, Sendable {
    public var viewer: String
    public var until: Date

    public static let lasts: TimeInterval = 5 * 60

    public init(viewer: String, until: Date = Date().addingTimeInterval(HostApproval.lasts)) {
        self.viewer = viewer
        self.until = until
    }

    /// Whether its time is not over. With more left than it was given the clock was set back: then nobody knows how long ago it was. (The file keeps whole seconds, hence
    /// the one more.)
    public func counts(now: Date = Date()) -> Bool {
        let left = until.timeIntervalSince(now)
        return left > 0 && left <= HostApproval.lasts + 1
    }

    public func approves(_ question: DeskQuestion, now: Date = Date()) -> Bool {
        counts(now: now) && question.viewer == viewer
    }
}

/// The person's answer to a question (the app writes it, the extension reads it).
public struct HostAnswer: Codable, Equatable, Sendable {
    public var session: String
    public var allow: Bool
    public init(session: String, allow: Bool) {
        self.session = session
        self.allow = allow
    }
}

/// The files and the signals between the app and its broadcast extension: JSON files in the app group, Darwin notifications as the knock ("look again").
public final class Bridge: @unchecked Sendable {
    public static let appGroup = "group.info.schmoldt.quickdesk"

    public enum Signal: String, CaseIterable, Sendable {
        case status = "info.schmoldt.quickdesk.status"
        case answer = "info.schmoldt.quickdesk.answer"
        /// The person ends the session (the red bar's "Beenden"); the broadcast and the host stay.
        case endSession = "info.schmoldt.quickdesk.end-session"
        /// The person stops sharing altogether: the extension ends the broadcast.
        case stop = "info.schmoldt.quickdesk.stop"
        /// The person sends the supporter a text (Bridge.outgoing).
        case sendText = "info.schmoldt.quickdesk.send-text"
    }

    public let folder: URL

    public init?(group: String = Bridge.appGroup) {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        folder = container.appendingPathComponent("QuickDesk", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Tests: a folder of their own.
    public init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    public var config: HostConfig? {
        get { read("config.json") }
        set { write(newValue, "config.json") }
    }

    public var status: HostStatus? {
        get { read("status.json") }
        set { write(newValue, "status.json") }
    }

    public var answer: HostAnswer? {
        get { read("answer.json") }
        set { write(newValue, "answer.json") }
    }

    public var approval: HostApproval? {
        get { read("approval.json") }
        set { write(newValue, "approval.json") }
    }

    public var allowed: AllowedSession? {
        get { read("allowed.json") }
        set { write(newValue, "allowed.json") }
    }

    /// Whether the approval covers this question - and uses it up: one yes lets one connection in. True only for the one who took the file away.
    public func takeApproval(for question: DeskQuestion, now: Date = Date()) -> Bool {
        guard let approval else { return false }
        guard approval.approves(question, now: now) else {
            if !approval.counts(now: now) { self.approval = nil }
            return false
        }
        return remove("approval.json")
    }

    /// The person's answer, used up as well: it is for the question it was given to, not for a later one.
    public func takeAnswer() -> HostAnswer? {
        let given = answer
        answer = nil
        return given
    }

    /// Nobody may watch any more: the allowed session, the viewer's next connection, an answer and a text still on their way are void.
    public func revoke() {
        allowed = nil
        approval = nil
        answer = nil
        outgoing = nil
    }

    // ---- texts (Matgate step 17 C) ----

    /// A text of the person on its way to the extension, whose host sends it.
    public var outgoing: SessionText? {
        get { read("text-out.json") }
        set { write(newValue, "text-out.json") }
    }

    public func takeOutgoing() -> SessionText? {
        let given = outgoing
        outgoing = nil
        return given
    }

    private static let textPrefix = "text-in-"

    /// Keeps a text of the supporter until the person puts it away. Each has a file of its own: the host writes and the app deletes, and neither undoes the other's work.
    /// False when it could not be written: then it has not arrived.
    public func keep(_ text: SessionText) -> Bool {
        guard SessionText.isId(text.id), write(text, Bridge.textPrefix + text.id + ".json") else { return false }
        for old in texts.dropFirst(SessionText.kept) { removeText(old.id) }
        return true
    }

    /// The supporter's texts, the newest first. Those of the last use of QuickDesk are gone (HostConfig.lasts).
    public var texts: [SessionText] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let all: [SessionText] = names.filter { $0.hasPrefix(Bridge.textPrefix) }.compactMap { name in
            guard let text: SessionText = read(name) else { return nil }
            guard abs(text.at.timeIntervalSinceNow) < HostConfig.lasts else {
                _ = remove(name)
                return nil
            }
            return text
        }
        return all.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
    }

    public func removeText(_ id: String) {
        guard SessionText.isId(id) else { return }
        _ = remove(Bridge.textPrefix + id + ".json")
    }

    /// Nothing one support wrote stays for the next one, who sees the page.
    public func forgetTexts(except viewer: String? = nil) {
        for text in texts where viewer == nil || text.viewer != viewer { removeText(text.id) }
    }

    /// Says that the allowed session still runs - in the file that is there, never in a new one: the app may have taken the permission away a moment ago, and a file
    /// written after that would bring it back.
    public func renew(_ allowed: AllowedSession) {
        guard let data = Bridge.encoded(allowed), let file = try? FileHandle(forWritingTo: folder.appendingPathComponent("allowed.json")) else { return }
        try? file.write(contentsOf: data)
        try? file.truncate(atOffset: UInt64(data.count))
        try? file.close()
    }

    /// False when it was not there (any more).
    private func remove(_ name: String) -> Bool {
        do {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            return true
        } catch {
            return false
        }
    }

    private static func encoded<Value: Encodable>(_ value: Value) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(value)
    }

    private func read<Value: Decodable>(_ name: String) -> Value? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Value.self, from: data)
    }

    /// False when it could not be written.
    @discardableResult
    private func write<Value: Encodable>(_ value: Value?, _ name: String) -> Bool {
        guard let value else { return remove(name) }
        let url = folder.appendingPathComponent(name)
        guard let data = Bridge.encoded(value) else { return false }
        // the file is only readable while the device is unlocked or was unlocked once since it started (the extension runs while the person uses the phone)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        do {
            try data.write(to: url, options: options)
            return true
        } catch {
            return false
        }
    }

    // ---- Darwin notifications: a knock without content, across the app and the extension ----

    public static func post(_ signal: Signal) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(signal.rawValue as CFString), nil, nil, true)
    }

    private var handlers: [String: () -> Void] = [:]
    private let lock = NSLock()

    /// Calls `handler` (on any thread) whenever `signal` is posted, by either side.
    public func observe(_ signal: Signal, _ handler: @escaping () -> Void) {
        lock.withLock { handlers[signal.rawValue] = handler }
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), observer, { _, observer, name, _, _ in
            guard let observer, let name else { return }
            let bridge = Unmanaged<Bridge>.fromOpaque(observer).takeUnretainedValue()
            let handler = bridge.lock.withLock { bridge.handlers[name.rawValue as String] }
            handler?()
        }, signal.rawValue as CFString, nil, .deliverImmediately)
    }

    deinit {
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
    }
}
