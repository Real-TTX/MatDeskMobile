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
    /// Refreshed every few seconds while the extension lives: an older one means it was ended without a word (the system stopped the broadcast).
    public var heartbeat: Date

    public init(phase: Phase, problem: String? = nil, deskId: String? = nil, registration: QuickRegistration? = nil, question: DeskQuestion? = nil,
                viewer: String? = nil, since: Date? = nil, heartbeat: Date = Date()) {
        self.phase = phase
        self.problem = problem
        self.deskId = deskId
        self.registration = registration
        self.question = question
        self.viewer = viewer
        self.since = since
        self.heartbeat = heartbeat
    }

    public static let heartbeatEvery: TimeInterval = 2
    public var isAlive: Bool { phase != .stopped && Date().timeIntervalSince(heartbeat) < HostStatus.heartbeatEvery * 4 }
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
        return now.timeIntervalSince(onlineSince) >= patience
    }
}

/// The person allowed a session in the app, before the screen was shared (docs/CONCEPT.md › 2): the broadcast's host accepts this viewer's next connection without
/// asking again, until `until` (the password is still checked). Gone when the person ends the session or stops sharing.
public struct HostApproval: Codable, Equatable, Sendable {
    public var viewer: String
    public var until: Date

    public static let lasts: TimeInterval = 5 * 60

    public init(viewer: String, until: Date = Date().addingTimeInterval(HostApproval.lasts)) {
        self.viewer = viewer
        self.until = until
    }

    public func approves(_ question: DeskQuestion, now: Date = Date()) -> Bool {
        now < until && question.viewer == viewer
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
        case renewPassword = "info.schmoldt.quickdesk.renew-password"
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

    private func read<Value: Decodable>(_ name: String) -> Value? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Value.self, from: data)
    }

    private func write<Value: Encodable>(_ value: Value?, _ name: String) {
        let url = folder.appendingPathComponent(name)
        guard let value else { try? FileManager.default.removeItem(at: url); return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return }
        // the file is only readable while the device is unlocked or was unlocked once since it started (the extension runs while the person uses the phone)
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: url, options: .atomic)
        #endif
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
