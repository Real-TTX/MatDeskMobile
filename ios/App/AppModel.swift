import DeskHost
import MatKit
import SwiftUI
import UIKit
import UserNotifications

/// What QuickDesk shows and does (the window of the desktop's QuickDesk, MatDeskDesktop `src/QuickDesk`): where it connects (a link `quickdesk://open/<code>`, else the
/// master server or an address the person types - not remembered beyond this use), the ID and the password, the question and the red bar.
/// The connection: while QuickDesk is open and nothing is shared, the app's own host holds it (online, can be asked; no picture). While the screen is shared, the
/// broadcast extension's host holds it (docs/CONCEPT.md › 2). A session allowed in the app is kept as an approval for the extension.
@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        /// No server yet: the person types the address of the support or takes the master server.
        case needAddress
        /// Asking the server for an ID.
        case preparing
        /// ID and password are there; the screen is not shared yet.
        case ready
        /// The broadcast runs: the host is online (or connecting).
        case sharing
        /// The server will not have this program (quickdesk_off, invite_required, invite_unknown ...).
        case failed(String)
    }

    @Published private(set) var phase: Phase = .needAddress
    @Published private(set) var target: QuickDeskTarget?
    @Published private(set) var deskId: String?
    @Published private(set) var password = DeskHandshake.newPassword()
    @Published private(set) var status: HostStatus?
    @Published private(set) var brand: DeskBrand?
    @Published private(set) var logo: UIImage?
    @Published private(set) var serverName: String?
    @Published var question: DeskQuestion?
    @Published private(set) var problem: String?
    /// The state of the app's own host (nil while it does not run).
    @Published private(set) var appStatus: HostStatus?
    /// The person allowed a session in the app: now the screen must be shared (the card says so).
    @Published private(set) var allowedViewer: String?
    /// QuickDesk went to the background without sharing: it was offline meanwhile.
    @Published private(set) var wasAway = false

    private let bridge = Bridge()
    private var registration: QuickRegistration?
    private var pcKey: String?
    private var poll: Timer?
    private var appHost: QuickDeskHost?
    private var appRunning: Task<Void, Never>?
    private var pending: (question: DeskQuestion, answer: CheckedContinuation<Bool, Never>)?
    private var active = true
    /// When the broadcast's host was first seen online (HostTurn).
    private var broadcastOnline: Date?
    /// QuickDesk in the background: the app's host is held for a moment, so that a broadcast that is just starting can take its session over.
    private var holding = UIBackgroundTaskIdentifier.invalid
    private var letGo: Task<Void, Never>?
    static let holdsInBackground: TimeInterval = 20
    /// Since when QuickDesk is in front (staysAwake).
    private var frontSince = Date()
    /// How long the screen stays on for somebody who only waits to be called.
    static let waitsAwake: TimeInterval = 10 * 60

    init() {
        bridge?.observe(.status) { [weak self] in
            Task { @MainActor in self?.readStatus() }
        }
        if let config = bridge?.config, Date().timeIntervalSince(config.written) < 12 * 3600 {
            // the app was ended while the broadcast ran (or a moment before): the same server, ID and password
            target = config.target
            password = config.password
            registration = config.registration
            deskId = config.registration?.deskId
            pcKey = config.pcKey
            phase = .ready
            Task { await loadBrand() }
        }
        readStatus()
        #if DEBUG
        // tests in the simulator: a link without the system asking first (SIMCTL_CHILD_QUICKDESK_OPEN=quickdesk://open/<code>)
        if let link = ProcessInfo.processInfo.environment["QUICKDESK_OPEN"], let url = URL(string: link) { open(url) }
        #endif
        startAppHost()
        poll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.readStatus() }
        }
    }

    // ---- where to connect ----

    /// A link of the support (quickdesk://open/<code>). False when it is none.
    @discardableResult
    func open(_ url: URL) -> Bool {
        guard let found = QuickDeskTarget.parse(url.absoluteString) else { return false }
        if status?.isAlive == true, target != found {
            problem = String(localized: "End the current sharing first, then open the link again.")
            return true
        }
        start(found)
        return true
    }

    func useMaster() { start(QuickDeskTarget(server: QuickDeskTarget.masterURL)) }

    /// What the person typed ("support.firma.de"); false when it is no address.
    func use(typed: String) -> Bool {
        guard let server = QuickDeskTarget.server(typed: typed) else { return false }
        start(QuickDeskTarget(server: server))
        return true
    }

    func changeServer() {
        guard status?.isAlive != true else { return }
        stopAppHost()
        target = nil
        brand = nil
        logo = nil
        registration = nil
        deskId = nil
        bridge?.config = nil
        phase = .needAddress
    }

    private func start(_ found: QuickDeskTarget) {
        stopAppHost()
        bridge?.approval = nil
        allowedViewer = nil
        target = found
        brand = nil
        logo = nil
        serverName = nil
        registration = nil
        deskId = nil
        problem = nil
        password = DeskHandshake.newPassword()
        pcKey = PcKey.compute(machineId: DeviceIdentity.id, server: found.server)
        phase = .preparing
        writeConfig()
        Task {
            await loadBrand()
            await register()
        }
    }

    private func register() async {
        guard let target else { return }
        let api = DeskServerAPI(server: target.server)
        if let info = try? await api.info() { serverName = QuickDeskTarget.cleanName(info.name) }
        do {
            let (registered, _) = try await api.register(name: DeviceIdentity.name, version: DeviceIdentity.version, device: DeviceIdentity.device,
                                                         target: target, pcKey: pcKey)
            guard self.target == target else { return }
            registration = registered
            deskId = registered.deskId
            phase = status?.isAlive == true ? .sharing : .ready
            writeConfig()
            startAppHost()
        } catch RegistrationError.refused(let word) {
            phase = .failed(word)
        } catch {
            // not reachable now: the app's host keeps trying (it registers itself)
            phase = .ready
            startAppHost()
        }
    }

    private func loadBrand() async {
        guard let target else { return }
        guard let (found, data) = await DeskServerAPI(server: target.server).brand(code: target.code) else { return }
        brand = found
        logo = data.flatMap(UIImage.init(data:))
    }

    private func writeConfig() {
        guard let target else { return }
        let bounds = UIScreen.main.nativeBounds
        bridge?.config = HostConfig(target: target, deviceName: DeviceIdentity.name, device: DeviceIdentity.device, version: DeviceIdentity.version,
                                    password: password, pcKey: pcKey, registration: registration,
                                    screen: PixelSize(width: Int(bounds.width), height: Int(bounds.height)))
    }

    // ---- the app's own host: online while QuickDesk is open and nothing is shared ----

    private var extensionAlive: Bool { bridge?.status?.isAlive == true }

    func startAppHost() {
        guard appHost == nil, active, !extensionAlive, let target, phase == .ready else { return }
        let bounds = UIScreen.main.nativeBounds
        let config = HostConfig(target: target, deviceName: DeviceIdentity.name, device: DeviceIdentity.device, version: DeviceIdentity.version,
                                password: password, pcKey: pcKey, registration: registration,
                                screen: PixelSize(width: Int(bounds.width), height: Int(bounds.height)))
        let host = QuickDeskHost(config: config, role: .app) { [weak self] question in
            await self?.ask(question) ?? false
        }
        let bridge = self.bridge
        host.mayConnect = { !(bridge?.status?.isAlive == true) }
        host.changed = { [weak self, weak host] status in
            Task { @MainActor in
                // the last word of a host that was stopped comes late: it must not be taken for the one that runs now (that one ran on unseen, the next one took its
                // connection, and both kept taking it from each other)
                guard let self, let host, self.appHost === host else { return }
                self.appHostChanged(status)
            }
        }
        appHost = host
        appStatus = host.status
        appRunning = Task { await host.run() }
    }

    func stopAppHost() {
        appRunning?.cancel()
        appRunning = nil
        appHost = nil
        appStatus = nil
        dropPending()
        endHold()
    }

    /// An open question of the app's host that nobody can answer any more is no.
    private func dropPending() {
        if let pending {
            self.pending = nil
            pending.answer.resume(returning: false)
            if question?.session == pending.question.session { question = nil }
        }
    }

    private func appHostChanged(_ status: HostStatus) {
        appStatus = status
        if let renewed = status.registration, renewed != registration {
            // a new token (the server had forgotten the old one): the extension takes this one
            registration = renewed
            deskId = renewed.deskId
            writeConfig()
        }
        if status.phase == .online { problem = nil; wasAway = false }
        if status.phase == .failed, let word = status.problem { phase = .failed(word) }
        if status.phase == .stopped {
            // the broadcast's host took the connection over (mayConnect): a session that was allowed went with it
            appHost = nil
            appRunning = nil
            appStatus = nil
            dropPending()
            endHold()
        }
    }

    /// The app's host asks: the fixed question in the app (an approval from before for the same viewer answers it). No answer within the time is no.
    private func ask(_ asked: DeskQuestion) async -> Bool {
        if bridge?.approval?.approves(asked) == true { return true }
        return await withCheckedContinuation { continuation in
            if let before = pending { before.answer.resume(returning: false) }
            pending = (asked, continuation)
            question = asked
            if !active { notify("question-\(asked.session)", String(localized: "\(asked.viewer) wants to view your screen. Tap here to answer.")) }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(DeskHandshake.answerTime * 1_000_000_000))
                guard let self, let open = self.pending, open.question.session == asked.session else { return }
                self.pending = nil
                if self.question?.session == asked.session { self.question = nil }
                open.answer.resume(returning: false)
            }
        }
    }

    /// QuickDesk came to the front or went away. In the background the app's host cannot hold its connection for long (iOS suspends the app): it goes on for some
    /// seconds - the person may have left while iOS counts down to the broadcast, whose host then takes the session over -, then it stops, and a notification says
    /// QuickDesk has to stay open until the person shares.
    func scene(active: Bool) {
        self.active = active
        if active {
            endHold()
            frontSince = Date()
            readStatus()
            startAppHost()
        } else if appHost != nil, letGo == nil {
            holding = UIApplication.shared.beginBackgroundTask(withName: "quickdesk-host") { [weak self] in
                MainActor.assumeIsolated { self?.letGoInBackground() }
            }
            letGo = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(AppModel.holdsInBackground * 1_000_000_000))
                if !Task.isCancelled { self?.letGoInBackground() }
            }
        }
    }

    private func letGoInBackground() {
        guard !active, appHost != nil else { endHold(); return }
        let shared = extensionAlive
        if !shared {
            wasAway = true
            notify("keep-open", String(localized: "QuickDesk has to stay open until you share your screen."))
        }
        stopAppHost()
    }

    private func endHold() {
        letGo?.cancel()
        letGo = nil
        guard holding != .invalid else { return }
        UIApplication.shared.endBackgroundTask(holding)
        holding = .invalid
    }

    private func notify(_ identifier: String, _ text: String) {
        let content = UNMutableNotificationContent()
        content.title = "QuickDesk"
        content.body = text
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    // ---- the screen stays on ----

    /// iOS ends the broadcast when the screen locks (21.12.2026, on a real iPhone), and nobody can start it again but the person. So the device does not lock by itself
    /// while QuickDesk is in front and shares, is asked or was just allowed - and for ten minutes while it only waits. In another app iOS leaves no way: the card says
    /// where the person sets "Auto-Lock".
    static func staysAwake(active: Bool, busy: Bool, waiting: Bool, frontFor: TimeInterval) -> Bool {
        active && (busy || (waiting && frontFor < waitsAwake))
    }

    private func keepAwake() {
        let awake = AppModel.staysAwake(active: active, busy: isSharing || allowedViewer != nil || question != nil, waiting: appHost != nil,
                                        frontFor: Date().timeIntervalSince(frontSince))
        if UIApplication.shared.isIdleTimerDisabled != awake { UIApplication.shared.isIdleTimerDisabled = awake }
    }

    /// Online for the support: the app's host or the broadcast's is connected.
    var isOnline: Bool { isSharing ? status?.phase == .online : appStatus?.phase == .online }

    // ---- the sharing ----

    var isSharing: Bool { status?.isAlive == true }
    var viewer: String? { isSharing ? status?.viewer : nil }

    private func readStatus() {
        guard let bridge else { return }
        let read = bridge.status
        status = read
        if let read, read.isAlive {
            // the broadcast's host takes the connection over: the app does NOT hang up - the server moves the allowed session only from an open socket and closes
            // the app's itself (HostTurn)
            if read.phase == .online { broadcastOnline = broadcastOnline ?? Date() } else { broadcastOnline = nil }
            if appHost != nil, HostTurn.appLetsGo(broadcast: read, onlineSince: broadcastOnline) { stopAppHost() }
            allowedViewer = nil
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["keep-open"])
            if let id = read.deskId { deskId = id }
            if let registered = read.registration { registration = registered }
            if case .failed = phase {} else if target != nil { phase = .sharing }
            if read.phase == .failed, let word = read.problem { phase = .failed(word) }
            // the open question, once; it goes when it is answered or void
            if let asked = read.question, question?.session != asked.session { question = asked }
            if read.question == nil, pending == nil { question = nil }
        } else {
            broadcastOnline = nil
            if phase == .sharing { phase = target == nil ? .needAddress : .ready }
            if pending == nil { question = nil }
            startAppHost()
        }
        keepAwake()
    }

    func answer(_ allow: Bool) {
        guard let asked = question else { return }
        question = nil
        if let open = pending, open.question.session == asked.session {
            // the app's own host asked: allowed means the screen must be shared now (the server moves the session to the broadcast's host; an older server ends it,
            // then the broadcast's host accepts this viewer's next connection without asking)
            pending = nil
            if allow {
                bridge?.approval = HostApproval(viewer: asked.viewer)
                allowedViewer = asked.viewer
            }
            open.answer.resume(returning: allow)
            return
        }
        bridge?.answer = HostAnswer(session: asked.session, allow: allow)
        Bridge.post(.answer)
    }

    func endSession() {
        bridge?.approval = nil
        allowedViewer = nil
        if let appHost { Task { await appHost.endSession() } }
        Bridge.post(.endSession)
    }

    func stopSharing() {
        bridge?.approval = nil
        Bridge.post(.stop)
    }

    /// A new password (only before the sharing; during it the extension has the one it started with).
    func newPassword() {
        guard !isSharing else { return }
        password = DeskHandshake.newPassword()
        writeConfig()
        // the app's host checks the new one
        stopAppHost()
        startAppHost()
    }

    func askForNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// What the server's word for a refusal means.
    static func explain(_ word: String) -> String {
        switch word {
        case "quickdesk_off": return String(localized: "Your support has switched QuickDesk off on this server.")
        case "invite_required": return String(localized: "This server only takes QuickDesk with an invitation. Ask your support for a link.")
        case "invite_unknown": return String(localized: "The invitation is not valid (any more). Ask your support for a new link.")
        case "organisation_blocked": return String(localized: "The server does not accept this program for your support.")
        default: return String(localized: "The server does not accept this program.")
        }
    }
}

/// What this device is to the server: its name, phone or tablet, the version, and its id (a random UUID made once, kept in this device's keychain - the server only
/// ever sees PcKey's HMAC of it).
enum DeviceIdentity {
    static var name: String { UIDevice.current.name }
    static var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "phone" }
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    static var id: String {
        let store = KeychainStore(service: "info.schmoldt.quickdesk", accessible: .afterFirstUnlockThisDeviceOnly)
        if let id = store.read("device-id") { return id }
        let id = UUID().uuidString
        _ = store.write(id, account: "device-id")
        return id
    }
}
