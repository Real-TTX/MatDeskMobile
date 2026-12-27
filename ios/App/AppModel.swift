import DeskHost
import MatKit
import SwiftUI
import UIKit
import UserNotifications

/// What QuickDesk shows and does (the window of the desktop's QuickDesk, MatDeskDesktop `src/QuickDesk`): where it connects (a link `quickdesk://open/<code>`, else the
/// master server or an address the person types - not remembered beyond this use), the ID and the password, the question and the red bar.
/// The connection: while QuickDesk is open and nothing is shared, the app's own host holds it (online, can be asked; no picture). While the screen is shared, the
/// broadcast extension's host holds it (docs/CONCEPT.md › 2). A session allowed in the app goes on there (Bridge.allowed; Bridge.approval for an older server).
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
        /// The server will not have this program (quickdesk_off, invite_required, invite_unknown ...), or there is no desk server at the address
        /// (QuickDeskHost.noDeskServer).
        case failed(String)
    }

    /// What the address form says about the text the person typed there.
    enum Typed: Equatable {
        case nothing
        /// Neither a link nor an address.
        case invalid
        /// A link of the support, but not all of it.
        case cut
        /// The server is being asked whether it is one for QuickDesk.
        case checking
        /// No desk server answers there.
        case unanswered
        /// Nothing answers there, in the own network: perhaps iOS does not let QuickDesk use it.
        case ownNetwork
        /// Something answers, but not over a connection iOS trusts.
        case notSecure

        /// The sentence below the field.
        @MainActor var line: String? {
            switch self {
            case .nothing: nil
            case .invalid: String(localized: "That is neither a link nor an address. Example: support.example.com")
            case .cut: AppModel.linkIsCut
            case .checking: String(localized: "Checking the address …")
            case .unanswered: String(localized: "No QuickDesk server answers at this address. Check the address and your internet connection.")
            case .ownNetwork:
                String(localized: "No QuickDesk server answers at this address. Check the address, your Wi-Fi and whether QuickDesk may use the local network: Settings › Privacy & Security › Local Network.")
            case .notSecure: AppModel.serverIsNotSecure
            }
        }
    }

    @Published private(set) var phase: Phase = .needAddress
    @Published private(set) var typed: Typed = .nothing
    /// The server "Other address" left, with the password the person may have read out already: "Cancel" in the address form brings both back.
    @Published private(set) var previous: (target: QuickDeskTarget, password: String)?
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
    /// The screen is shared, nobody watches right now, and this supporter's yes still counts: they see it without another question.
    @Published private(set) var expected: String?
    /// QuickDesk went to the background without sharing: it was offline meanwhile.
    @Published private(set) var wasAway = false
    /// Whether this server was ever reached: only then iOS asks the person for notifications (checkNotifications).
    @Published private(set) var everOnline = false
    /// The person does not see in another app when the support asks.
    @Published private(set) var notificationsOff = false
    /// What the supporter has written, the newest first (Bridge.texts). It stays when the session is over, until the person puts it away or allows somebody else.
    @Published private(set) var texts: [SessionText] = []
    /// What the person is writing to the supporter, and how far their last text has come.
    @Published var draft = ""
    @Published private(set) var sending: Sending?
    /// Whom the texts on the page are from and for.
    private var partner: String?
    /// Somebody has seen the screen, or the person stopped sharing: the help is over (remindsToStay).
    private var served = false
    /// Whoever watches the broadcast, or was allowed right before it began: when they are gone, the page says so (noticeLeaving).
    private var watching: String?
    /// The person tapped "Stop sharing": nobody has to tell them that it ended.
    private var stoppedHere = false

    private let bridge: Bridge?
    private let session: URLSession
    private let notifications: Notifications
    private let clipboard: (String) -> Void
    /// The time, for whatever a test sets it: the age of the configuration (care) and of an answer (isAnswered), the patience with an address (check), how long nobody has
    /// watched the broadcast (noticeLeaving), how long a text is waited for (hear).
    private let clock: () -> Date
    private var checkingNotifications: Task<Void, Never>?
    private var registration: QuickRegistration?
    private var pcKey: String?
    private var poll: Timer?
    /// When the extension's configuration was written (keepConfigFresh).
    private var configWritten = Date.distantPast
    /// Asks the server for its name, its design and an ID - or first of all who is there (check); ended when the person takes another address meanwhile.
    private var starting: Task<Void, Never>?
    private var appHost: QuickDeskHost?
    private var appRunning: Task<Void, Never>?
    /// The open question of the app's own host, which waits in `answers` (a question of the extension's host comes with its status).
    private var asking: DeskQuestion?
    private let answers = AnswerBox()
    /// The question of the extension's host the person has just answered: it stays in the status until the extension has read the answer.
    private var answered: (session: String, at: Date)?
    /// Since when the app's host is online with nobody there (alone), and the broadcast's.
    private var aloneSince: Date?
    private var broadcastAloneSince: Date?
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

    /// Tests give a folder, a session, notifications, a clipboard and a clock of their own.
    init(bridge: Bridge? = Bridge(), session: URLSession = .shared, notifications: Notifications = .system,
         clipboard: @escaping (String) -> Void = { UIPasteboard.general.string = $0 }, clock: @escaping () -> Date = { Date() }) {
        self.bridge = bridge
        self.session = session
        self.notifications = notifications
        self.clipboard = clipboard
        self.clock = clock
        answers.over = { session in notifications.remove("question-\(session)") }
        bridge?.observe(.status) { [weak self] in
            Task { @MainActor in self?.readStatus() }
        }
        pickUp()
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

    /// What the last use left behind. While a broadcast runs (the app was ended meanwhile), its server, ID and password count, however old they are. Without one nobody may
    /// watch any more, and the server is forgotten after a while, with the password and the token (HostConfig.isFresh).
    private func pickUp() {
        let sharing = extensionAlive
        if !sharing { bridge?.revoke() }
        guard let config = bridge?.config, sharing || config.isFresh(now: clock()) else {
            bridge?.config = nil
            bridge?.forgetTexts()
            return
        }
        take(config)
        phase = .ready
    }

    private func take(_ config: HostConfig) {
        target = config.target
        password = config.password
        registration = config.registration
        deskId = config.registration?.deskId
        pcKey = config.pcKey
        configWritten = config.written
        starting?.cancel()
        starting = Task { [weak self] in await self?.loadBrand() }
    }

    /// A link of the support (quickdesk://open/<code>). False when it is none: a mail program broke it off, say. What runs goes on.
    @discardableResult
    func open(_ url: URL) -> Bool {
        // after days of rest the server of that time is forgotten first: the same link is a new start then, not one that is already there
        keepConfigFresh()
        guard let found = QuickDeskTarget.parse(url.absoluteString) else {
            problem = AppModel.linkIsCut
            return false
        }
        if found == target, !isRefused {
            // the same link once more ("tap the link again"): it only brings QuickDesk to the front - password, ID, question and what the person allowed stay
            problem = nil
            startAppHost()
            return true
        }
        connect(found, whileSharing: String(localized: "End the current sharing first, then open the link again."))
        return true
    }

    func useMaster() {
        connect(QuickDeskTarget(server: QuickDeskTarget.masterURL), whileSharing: String(localized: "End the current sharing first, then connect again."))
    }

    /// What the person typed or pasted. A link of the support - for QuickDesk, or for a browser - counts like one they tapped: many can only copy it, often with the whole
    /// message, a chat shows quickdesk:// as plain text. An address is asked first who is there: a typo is made easily, and the person hears of it at the field. False when
    /// it is neither.
    @discardableResult
    func use(typed text: String) -> Bool {
        let hint = String(localized: "End the current sharing first, then connect again.")
        if let found = QuickDeskTarget.pasted(text) {
            connect(found, whileSharing: hint)
            return true
        }
        if QuickDeskTarget.isCut(text) {
            typed = .cut
            return false
        }
        guard let server = QuickDeskTarget.server(typed: text) else {
            typed = .invalid
            return false
        }
        if staysWhileSharing(hint) { return true }
        starting?.cancel()
        problem = nil
        typed = .checking
        starting = Task { [weak self, session, clock] in
            let found = await AppModel.check(server, session, clock)
            guard let self, !Task.isCancelled else { return }
            self.typed = found
            if found == .nothing { self.connect(QuickDeskTarget(server: server), whileSharing: hint) }
        }
        return true
    }

    /// What there is to say about the address the person typed: `.nothing` when a desk server answers there. One that is only busy counts: the card says so, and QuickDesk
    /// tries again.
    private static func check(_ server: URL, _ session: URLSession, _ clock: () -> Date) async -> Typed {
        let patience = needsLocalNetwork(server) ? ownNetworkPatience : 0, begun = clock()
        while true {
            do {
                _ = try await DeskServerAPI(server: server, session: session).info()
                return .nothing
            } catch RegistrationError.unreachable where abs(clock().timeIntervalSince(begun)) < patience && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            } catch RegistrationError.unreachable where patience > 0 {
                return .ownNetwork
            } catch RegistrationError.unreachable, RegistrationError.noDeskServer {
                return .unanswered
            } catch RegistrationError.notSecure {
                return .notSecure
            } catch {
                return .nothing
            }
        }
    }

    /// A server in the own network, not on this device itself. iOS asks the person first whether QuickDesk may use that network, and refuses every request until they have
    /// answered (Apple TN3179) - for good when they said no. Nothing tells QuickDesk so: it looks as if nobody were there.
    static func needsLocalNetwork(_ server: URL) -> Bool { MatServer.isInOwnNetwork(server) && !["localhost", "127.0.0.1", "::1"].contains(server.host ?? "") }

    static let ownNetworkPatience: TimeInterval = 10

    static var linkIsCut: String { String(localized: "This link is incomplete. Copy all of it, or ask your support for a new one.") }
    static var serverIsNotSecure: String { String(localized: "QuickDesk can’t connect to this server securely (https). Please tell your support.") }

    /// The person goes on typing: what was said about the text before is over, and so is the check of it.
    func typesOn() {
        if typed == .checking { starting?.cancel() }
        if typed != .nothing { typed = .nothing }
    }

    private func connect(_ found: QuickDeskTarget, whileSharing hint: String) {
        if !staysWhileSharing(hint) { start(found) }
    }

    /// While the screen is shared nothing changes: the broadcast's host stays with the server it started with, and the app must not show another one. The hint says so.
    private func staysWhileSharing(_ hint: String) -> Bool {
        guard extensionAlive else { return false }
        // the card of the sharing first: it takes the place of whatever was there, also of a hint
        readStatus()
        problem = hint
        return true
    }

    /// Whether "Other address" is offered. Never while somebody asks, was allowed or watches: one tap would throw them out. Else always, also for whoever came with a link: it
    /// can be the wrong one, though its server answers - and "Cancel" leads back to it, with the same password.
    var offersOtherAddress: Bool { !isSharing && question == nil && allowedViewer == nil }

    /// "Other address": back to the address form, where "Cancel" leads back here.
    func changeServer() {
        guard !extensionAlive else { return }
        let left = target.map { (target: $0, password: password) } ?? previous
        forget()
        previous = left
    }

    /// No server any more: neither its password nor its token, and no "Cancel" that leads back to it.
    private func forget() {
        leave()
        previous = nil
        bridge?.config = nil
        phase = .needAddress
    }

    /// "Cancel" in the address form.
    func returnToPrevious() {
        guard let previous else { return }
        connect(previous.target, whileSharing: String(localized: "End the current sharing first, then connect again."))
    }

    /// "Try again" after a refusal, with the code of the link: the support may only just have switched QuickDesk on.
    func retry() {
        guard let target, !extensionAlive else { return }
        start(target)
    }

    private func start(_ found: QuickDeskTarget) {
        // the same server once more ("Try again", "Cancel"): the password the person has read out already still counts
        let before = target.map { (target: $0, password: password) } ?? previous
        leave()
        previous = nil
        served = false
        target = found
        password = before.flatMap { $0.target == found ? $0.password : nil } ?? DeskHandshake.newPassword()
        pcKey = PcKey.compute(machineId: DeviceIdentity.id, server: found.server)
        phase = .preparing
        writeConfig()
        starting = Task { [weak self] in
            await self?.loadBrand()
            await self?.register()
        }
    }

    /// Nothing of the server before stays: neither whom the person allowed nor what it still answers.
    private func leave() {
        starting?.cancel()
        starting = nil
        stopAppHost()
        bridge?.revoke()
        forgetTexts()
        allowedViewer = nil
        target = nil
        brand = nil
        logo = nil
        serverName = nil
        registration = nil
        deskId = nil
        problem = nil
        typed = .nothing
        everOnline = false
        wasAway = false
    }

    /// Whether what `begun` answered still counts: it can take half a minute, and the person may have taken another address meanwhile. Asked after every wait.
    private func isCurrent(_ begun: QuickDeskTarget) -> Bool { !Task.isCancelled && target == begun }

    private func register() async {
        guard let target else { return }
        let api = DeskServerAPI(server: target.server, session: session)
        do {
            // first who is there: the name of this device and the invitation are only for a desk server
            let info = try await api.info()
            guard isCurrent(target) else { return }
            serverName = QuickDeskTarget.cleanName(info.name)
            let (registered, _) = try await api.register(name: DeviceIdentity.name, version: DeviceIdentity.version, device: DeviceIdentity.device,
                                                         target: target, pcKey: pcKey)
            guard isCurrent(target) else { return }
            registration = registered
            deskId = registered.deskId
            phase = status?.isAlive == true ? .sharing : .ready
            writeConfig()
            startAppHost()
        } catch {
            guard isCurrent(target) else { return }
            switch error {
            case RegistrationError.refused(let word): phase = .failed(word)
            case RegistrationError.noDeskServer: phase = .failed(QuickDeskHost.noDeskServer)
            default:
                // not reachable now: the app's host keeps trying (it registers itself), and the card says so
                phase = .ready
                startAppHost()
            }
        }
    }

    private func loadName() async {
        guard let target, let info = try? await DeskServerAPI(server: target.server, session: session).info(), isCurrent(target) else { return }
        serverName = QuickDeskTarget.cleanName(info.name)
    }

    private func loadBrand() async {
        guard let target else { return }
        let found = await DeskServerAPI(server: target.server, session: session).brand(code: target.code)
        guard isCurrent(target), let (design, data) = found else { return }
        brand = design
        logo = data.flatMap(UIImage.init(data:))
    }

    private func writeConfig() {
        guard let target else { return }
        let bounds = UIScreen.main.nativeBounds
        configWritten = clock()
        bridge?.config = HostConfig(target: target, deviceName: DeviceIdentity.name, device: DeviceIdentity.device, version: DeviceIdentity.version,
                                    password: password, pcKey: pcKey, registration: registration,
                                    screen: PixelSize(width: Int(bounds.width), height: Int(bounds.height)), written: configWritten)
    }

    /// What becomes of the server with its password and its token (docs/CONCEPT.md › 3).
    enum ConfigCare { case keep, write, forget }

    /// They are for one use of QuickDesk. While it is open they are written anew every hour: the extension takes no old ones (HostConfig.isFresh). Nobody has used it for
    /// twelve hours, neither the app nor a broadcast (`used`: its last sign of life): they are forgotten - iOS lets an app rest for days, and it went on with the support of
    /// that time. A clock that was set back is no reason to: then they are written with the right time.
    static func care(written: Date, used: Date?, now: Date) -> ConfigCare {
        let wasUsed = used.map { abs(now.timeIntervalSince($0)) < HostConfig.lasts } ?? false
        if now.timeIntervalSince(written) >= HostConfig.lasts, !wasUsed { return .forget }
        return abs(now.timeIntervalSince(written)) >= configKept ? .write : .keep
    }

    static let configKept: TimeInterval = 3600

    /// Asked before anything is done with them: after a rest the timer can come before `scene`.
    private func keepConfigFresh() {
        guard target != nil || previous != nil, !extensionAlive else { return }
        switch AppModel.care(written: configWritten, used: bridge?.status?.heartbeat, now: clock()) {
        case .keep: break
        case .write: if phase == .ready { writeConfig() }
        case .forget: forget()
        }
    }

    // ---- the app's own host: online while QuickDesk is open and nothing is shared ----

    private var extensionAlive: Bool { bridge?.status?.isAlive == true }
    private var isRefused: Bool { if case .failed = phase { true } else { false } }

    func startAppHost() {
        guard appHost == nil, active, !extensionAlive, let target, phase == .ready else { return }
        let bounds = UIScreen.main.nativeBounds
        let config = HostConfig(target: target, deviceName: DeviceIdentity.name, device: DeviceIdentity.device, version: DeviceIdentity.version,
                                password: password, pcKey: pcKey, registration: registration,
                                screen: PixelSize(width: Int(bounds.width), height: Int(bounds.height)))
        let bridge = self.bridge
        let host = QuickDeskHost(config: config, role: .app, bridge: bridge, confirm: { [weak self] question in await self?.ask(question) ?? false }, session: session)
        host.mayConnect = { !(bridge?.status?.isAlive == true) }
        host.changed = { [weak self, weak host] _ in
            Task { @MainActor in
                // the last word of a host that was stopped comes late: it must not be taken for the one that runs now (that one ran on unseen, the next one took its
                // connection, and both kept taking it from each other)
                guard let self, let host, self.appHost === host else { return }
                // as it is by now: a word from before "End" would bring the supporter's name back
                self.appHostChanged(host.status)
            }
        }
        host.textCame = { [weak self] viewer in
            Task { @MainActor in self?.textCame(viewer) }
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
        aloneSince = nil
        dropQuestion()
        endHold()
    }

    /// An open question of the app's host that nobody can answer any more is no.
    private func dropQuestion() {
        answers.cancelAll()
        guard let asked = asking else { return }
        asking = nil
        if question == asked { question = nil }
    }

    private func appHostChanged(_ status: HostStatus) {
        if AppModel.hasCome(appStatus, status) { problem = nil }
        appStatus = status
        aloneSince = AppModel.alone(status, since: aloneSince)
        showAllowed()
        if let renewed = status.registration, renewed != registration {
            // a new token (the server had forgotten the old one): the extension takes this one
            registration = renewed
            deskId = renewed.deskId
            writeConfig()
        }
        if status.phase == .online {
            wasAway = false
            connected()
        }
        if status.phase == .failed, let word = status.problem {
            phase = .failed(word)
            // the broadcast's host was turned away as well: the reason is on the page now
            if problem == AppModel.sharingHasEnded { problem = nil }
            allowedViewer = nil
            // unless a broadcast has taken the session over meanwhile: it goes on there
            if !extensionAlive { bridge?.revoke() }
        }
        if status.phase == .stopped || status.phase == .failed {
            // the broadcast's host took the connection over (mayConnect), and a session that was allowed went with it - or the server turned this device away
            appHost = nil
            appRunning = nil
            appStatus = nil
            aloneSince = nil
            dropQuestion()
            endHold()
        }
    }

    /// The app's host asks: the fixed question in the app, every time. No answer within the time is no. It goes by itself when the supporter leaves or the connection
    /// breaks: the host takes it back (this task is cancelled).
    private func ask(_ asked: DeskQuestion) async -> Bool {
        if Task.isCancelled { return false }
        asking = asked
        question = asked
        if !active {
            notifications.post("question-\(asked.session)", String(localized: "\(ViewerName.shown(asked.viewer)) wants to view your screen. Tap here to answer."))
        }
        let allow = await answers.wait(for: asked.session, timeout: DeskHandshake.answerTime)
        if asking == asked { asking = nil }
        if question == asked { question = nil }
        return allow
    }

    // ---- the supporter the person allowed leaves before the screen is shared ----

    /// How long the app's host has to be online with nobody there before the supporter counts as gone: after a broken connection it looks the same at first, but the server
    /// brings the session back right after the host is online again (desk.handover).
    static let returnsWithin: TimeInterval = 3

    /// Since when nobody is there: nil while somebody watches or is asked for, and while the host is not online.
    static func alone(_ host: HostStatus?, since: Date?, now: Date = Date()) -> Date? {
        guard let host, host.phase == .online, host.viewer == nil, host.question == nil else { return nil }
        return since ?? now
    }

    /// Whether somebody is there who was not before (a question, or a viewer who needed none): then a hint is old. Being online alone does not make it old - the connection
    /// often comes back just when the person has tapped a broken link.
    static func hasCome(_ before: HostStatus?, _ now: HostStatus) -> Bool {
        (now.question != nil && now.question != before?.question) || (now.viewer != nil && now.viewer != before?.viewer)
    }

    static func hasLeft(aloneSince: Date?, now: Date = Date()) -> Bool {
        guard let aloneSince else { return false }
        return abs(now.timeIntervalSince(aloneSince)) >= returnsWithin
    }

    /// Whoever will see the screen as soon as it is shared is on the card - also when the server brought an allowed session back to this host, or a broadcast that was just
    /// starting ended without taking it over.
    private func showAllowed() {
        if !isSharing, let viewer = appHost?.status.viewer { allowedViewer = viewer }
    }

    /// Whom the person's yes still counts for, be it the session they allowed or one more connection of its supporter. Nil: nowhere any more, everybody is asked about.
    static func stillAllowed(_ allowed: AllowedSession?, _ approval: HostApproval?, now: Date = Date()) -> String? {
        if let allowed, allowed.covers(allowed.session, now: now) { return allowed.viewer }
        if let approval, approval.counts(now: now) { return approval.viewer }
        return nil
    }

    static func hasExpired(_ allowed: AllowedSession?, _ approval: HostApproval?, now: Date = Date()) -> Bool {
        stillAllowed(allowed, approval, now: now) == nil
    }

    /// The card no longer asks the person to share for somebody who is gone, and the device may lock again. The note does not say who ended it: the supporter hung up, or
    /// the connection was gone for too long (QuickDesk was in the background, the server is out of reach). Only without a connection the time of the yes is asked: while it
    /// is there, the host renews it, and after a jump of the clock it would seem over for a moment.
    private func noticeLeaving() {
        guard let gone = allowedViewer else { return }
        let isOver = isOnline ? AppModel.hasLeft(aloneSince: aloneSince) : AppModel.hasExpired(bridge?.allowed, bridge?.approval)
        guard isOver else { return }
        allowedViewer = nil
        bridge?.revoke()
        problem = AppModel.isGone(gone)
    }

    /// The same for whoever watched the broadcast: they hung up, the red bar was gone without a word, and the person did not know whether they are still being helped.
    private func noticeLeaving(_ broadcast: HostStatus) {
        broadcastAloneSince = AppModel.alone(broadcast, since: broadcastAloneSince, now: clock())
        guard let gone = watching, AppModel.hasLeft(aloneSince: broadcastAloneSince, now: clock()) else { return }
        watching = nil
        problem = AppModel.isGone(gone)
    }

    private static func isGone(_ viewer: String) -> String { String(localized: "\(ViewerName.shown(viewer)) is no longer connected.") }
    /// Said when the person did not end it in QuickDesk: they may not know why it ended.
    static var sharingHasEnded: String { String(localized: "Sharing has ended. That also happens when the screen locks.") }

    /// QuickDesk came to the front or went away. In the background the app's host cannot hold its connection for long (iOS suspends the app): it goes on for some
    /// seconds - the person may have left while iOS counts down to the broadcast, whose host then takes the session over -, then it stops, and a notification says
    /// QuickDesk has to stay open until the person shares.
    func scene(active: Bool) {
        self.active = active
        if active {
            endHold()
            frontSince = Date()
            notifications.remove(AppModel.keepOpen)
            notifications.remove(AppModel.textIsThere)
            readStatus()
            startAppHost()
            checkNotifications()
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

    /// The app's host stops: iOS suspends the app any moment.
    func letGoInBackground() {
        guard !active, appHost != nil else { endHold(); return }
        if AppModel.remindsToStay(shared: extensionAlive, served: served, allowed: allowedViewer != nil) {
            wasAway = true
            notifications.post(AppModel.keepOpen, String(localized: "QuickDesk has to stay open until you share your screen."))
        }
        stopAppHost()
    }

    /// Whether the person who left hears that QuickDesk has to stay open: as long as nobody has seen the screen, or when somebody they allowed waits for it. Once the help
    /// is over it would only unsettle them.
    static func remindsToStay(shared: Bool, served: Bool, allowed: Bool) -> Bool { !shared && (!served || allowed) }

    /// The notification that says it.
    static let keepOpen = "keep-open"

    private func endHold() {
        letGo?.cancel()
        letGo = nil
        guard holding != .invalid else { return }
        UIApplication.shared.endBackgroundTask(holding)
        holding = .invalid
    }

    // ---- the screen stays on ----

    /// iOS ends the broadcast when the screen locks (21.12.2026, on a real iPhone), and nobody can start it again but the person. So the device does not lock by itself
    /// while QuickDesk is in front and shares, is asked or was just allowed - and for ten minutes while it only waits. In another app iOS leaves no way: the card says
    /// where the person sets "Auto-Lock".
    static func staysAwake(active: Bool, busy: Bool, waiting: Bool, frontFor: TimeInterval) -> Bool {
        active && (busy || (waiting && abs(frontFor) < waitsAwake))
    }

    private func keepAwake() {
        let awake = AppModel.staysAwake(active: active, busy: isSharing || allowedViewer != nil || question != nil, waiting: appHost != nil,
                                        frontFor: Date().timeIntervalSince(frontSince))
        if UIApplication.shared.isIdleTimerDisabled != awake { UIApplication.shared.isIdleTimerDisabled = awake }
    }

    /// Online for the support: the app's host or the broadcast's is connected.
    var isOnline: Bool { host?.phase == .online }

    /// The first moments with a server: neither connected nor in trouble, there is nothing to do for the person yet.
    var isConnecting: Bool {
        switch (phase, host?.phase) {
        case (.preparing, _), (.ready, nil), (.ready, .starting), (.ready, .stopped), (.sharing, .starting): true
        default: false
        }
    }

    /// The host that holds the connection: the app's, or the broadcast's while the screen is shared.
    private var host: HostStatus? { isSharing ? status : appStatus }

    private func connected() {
        guard !everOnline else { return }
        everOnline = true
        checkNotifications()
        // QuickDesk was opened without a network, or started again: the server was not asked for its name yet, and perhaps not for its design
        guard serverName == nil else { return }
        starting?.cancel()
        starting = Task { [weak self] in
            await self?.loadName()
            if self?.brand == nil { await self?.loadBrand() }
        }
    }

    /// The support has them in its list, and nobody was let in yet: the person has nothing to do but wait. Only while it is true: offline nobody sees this device.
    var isWaitingInList: Bool { target?.code != nil && isOnline && viewer == nil && allowedViewer == nil }

    var statusLine: String {
        // whoever got an ID there was let through before, also by iOS
        let mayBeBlocked = deskId == nil && target.map { AppModel.needsLocalNetwork($0.server) } == true
        return AppModel.statusLine(host, invited: target?.code != nil, sharing: isSharing, mayBeBlocked: mayBeBlocked)
    }

    /// What the person has to know about the connection. `invited`: they came with a link, so the support sees them in its list and calls - there is nothing to read out.
    /// `mayBeBlocked`: iOS may not let QuickDesk use the local network the server is in (needsLocalNetwork).
    static func statusLine(_ host: HostStatus?, invited: Bool = false, sharing: Bool = false, mayBeBlocked: Bool = false) -> String {
        switch (host?.phase, host?.problem) {
        case (.online, _) where sharing:
            return invited ? String(localized: "Sharing is on. Your support will get in touch with you.")
                : String(localized: "Sharing is on. Tell your support your ID and password.")
        case (.online, _):
            return invited ? String(localized: "Ready. Your support will get in touch with you.") : String(localized: "Ready. Tell your support your ID and password.")
        case (.reconnecting, nil):
            // it was there until now, and QuickDesk is about to find out more
            return String(localized: "The connection was lost – QuickDesk is reconnecting.")
        case (.reconnecting, QuickDeskHost.unreachable) where mayBeBlocked:
            return String(localized: "The server can’t be reached. Check your Wi-Fi and whether QuickDesk may use the local network: Settings › Privacy & Security › Local Network.")
        case (.reconnecting, QuickDeskHost.unreachable):
            return String(localized: "The server can’t be reached. QuickDesk keeps trying – check your internet connection.")
        case (.reconnecting, QuickDeskHost.notSecure):
            return serverIsNotSecure
        case (.reconnecting, _):
            // it answers, but not now (too_many_hosts, http_503 …)
            return String(localized: "The server is busy right now. QuickDesk will try again shortly.")
        default:
            return String(localized: "Connecting to the server …")
        }
    }

    // ---- notifications ----

    /// In another app a notification is the only way a question reaches the person. iOS asks for them once ever: when QuickDesk is connected and has said what it will ask,
    /// not at the first start. The answer can change in the settings of iOS, so it is read whenever QuickDesk comes to the front.
    private func checkNotifications() {
        guard checkingNotifications == nil else { return }
        checkingNotifications = Task { [weak self, notifications] in
            var status = await notifications.status()
            if status == .notDetermined, let self, self.active, self.everOnline {
                await notifications.ask()
                status = await notifications.status()
            }
            self?.notificationsOff = AppModel.hidesQuestions(status)
            self?.checkingNotifications = nil
        }
    }

    static func hidesQuestions(_ status: UNAuthorizationStatus) -> Bool { status == .denied }

    /// Whether the card asks the person to stay in QuickDesk because of that. Not while somebody watches: nobody is asked about then, and the support would see QuickDesk
    /// instead of what it is about.
    var warnsOfMissedQuestions: Bool { notificationsOff && viewer == nil }

    // ---- the sharing ----

    var isSharing: Bool { status?.isAlive == true }
    var viewer: String? { isSharing ? status?.viewer : nil }

    private func readStatus() {
        guard let bridge else { return }
        let before = status, read = bridge.status
        status = read
        readTexts()
        if let read, read.isAlive {
            if AppModel.hasCome(before, read) {
                problem = nil
                watching = read.viewer
            } else if let allowedViewer {
                watching = allowedViewer
            }
            // the broadcast's host takes the connection over: the app does NOT hang up - the server moves the allowed session only from an open socket and closes
            // the app's itself (HostTurn)
            if read.phase == .online { broadcastOnline = broadcastOnline ?? Date() } else { broadcastOnline = nil }
            if appHost != nil, HostTurn.appLetsGo(broadcast: read, onlineSince: broadcastOnline) { stopAppHost() }
            allowedViewer = nil
            if read.viewer != nil { served = true }
            hear(read)
            notifications.remove(AppModel.keepOpen)
            // it runs with a server this app does not have: the card shows that one - and always "Stop sharing"
            if target == nil, let config = bridge.config { take(config) }
            if let id = read.deskId { deskId = id }
            if let registered = read.registration, registered != registration {
                // the server had forgotten the token, and the broadcast's host got a new one: the next broadcast begins with that, else it got another ID
                registration = registered
                writeConfig()
            }
            if read.phase == .online { connected() }
            if read.phase == .failed, let word = read.problem {
                phase = .failed(word)
            } else if phase != .sharing {
                // also when the server turned the app away before: what runs counts, and the card has "Stop sharing"
                phase = .sharing
                problem = nil
            }
            noticeLeaving(read)
            // online again, and the server has not brought them back: their session is over, and only a server from before the handover lets them in once more (HostApproval)
            let hasGone = AppModel.hasLeft(aloneSince: broadcastAloneSince, now: clock())
            expected = read.viewer == nil ? AppModel.stillAllowed(hasGone ? nil : bridge.allowed, bridge.approval) : nil
            // the open question, once; it goes when it is answered or void
            if let asked = read.question {
                if question?.session != asked.session, !isAnswered(asked) { question = asked }
            } else if question != asking {
                question = asking
            }
        } else {
            broadcastOnline = nil
            expected = nil
            if phase == .sharing {
                phase = target == nil ? .needAddress : .ready
                problem = stoppedHere ? nil : AppModel.sharingHasEnded
            }
            (watching, broadcastAloneSince, stoppedHere) = (nil, nil, false)
            if question != asking { question = asking }
            showAllowed()
            noticeLeaving()
            keepConfigFresh()
            startAppHost()
        }
        keepAwake()
    }

    /// The person's answer to the question they read. That one can be over by the time they tap (the supporter left), and the next supporter's be open already: a yes meant
    /// for one never counts for the other.
    func answer(_ allow: Bool, to asked: DeskQuestion) {
        guard question == asked else { return }
        question = nil
        if allow { meet(asked.viewer) }
        if asking == asked {
            // the app's own host asked: allowed means the screen must be shared now (the server moves the session to the broadcast's host; an older server ends it,
            // then the broadcast's host accepts this viewer's next connection without asking)
            asking = nil
            // written down first: from the yes on the supporter's bye can come, and it takes this away again (DeskHandshake.bye)
            if allow { bridge?.approval = HostApproval(viewer: asked.viewer) }
            let counts = answers.give(HostAnswer(session: asked.session, allow: allow))
            if allow, counts { allowedViewer = asked.viewer }
            if allow, !counts { bridge?.approval = nil }
            // the card still asked to share the screen for them: they were allowed, their connection was lost, and now they came back and were turned away
            if !allow, allowedViewer == asked.viewer { allowedViewer = nil }
            return
        }
        bridge?.answer = HostAnswer(session: asked.session, allow: allow)
        answered = (asked.session, clock())
        Bridge.post(.answer)
    }

    /// How long the extension may take to read an answer. After that the question comes up again: the answer did not get there.
    static let answerTakes: TimeInterval = 3

    private func isAnswered(_ asked: DeskQuestion) -> Bool {
        guard let answered, answered.session == asked.session else { return false }
        return abs(clock().timeIntervalSince(answered.at)) < AppModel.answerTakes
    }

    /// "End" and "Do not share" hold: what the person allowed is gone here at once, before any host or server hears of it.
    func endSession() {
        allowedViewer = nil
        watching = nil
        expected = nil
        bridge?.revoke()
        appHost?.endSession()
        Bridge.post(.endSession)
    }

    // ---- texts (Matgate step 17 C) ----

    /// The person's last text on its way to the supporter.
    struct Sending: Equatable {
        enum State: Equatable { case underWay, arrived, failed(String?) }
        var text: SessionText
        var state: State = .underWay
    }

    /// The notification that the supporter sent a text, without the text itself; the extension posts it as well.
    static let textIsThere = "text"

    /// Whether the page has a field for a text to the supporter: somebody watches, and their program takes texts.
    var takesText: Bool { viewer != nil && status?.takesText == true }

    /// The person let somebody in. What another supporter wrote, or was to read, is not for them: they see the page. Without a name nobody knows who it is.
    private func meet(_ viewer: String) {
        let isKnown = ViewerName.known(viewer) != nil
        if !isKnown || partner != viewer { (draft, sending) = ("", nil) }
        partner = viewer
        bridge?.forgetTexts(except: isKnown ? viewer : nil)
        readTexts()
    }

    private func forgetTexts() {
        bridge?.forgetTexts()
        (texts, draft, sending, partner) = ([], "", nil, nil)
    }

    private func readTexts() {
        guard let read = bridge?.texts, read != texts else { return }
        texts = read
    }

    /// A text came to the app's own host (the screen is not shared yet).
    private func textCame(_ viewer: String) {
        readTexts()
        if !active { notifications.post(AppModel.textIsThere, String(localized: "\(ViewerName.shown(viewer)) has sent you a text. Tap here to read it.")) }
    }

    /// Only this puts a text of the supporter into the clipboard.
    func copy(_ text: SessionText) { clipboard(text.text) }

    func putAway(_ text: SessionText) {
        bridge?.removeText(text.id)
        texts.removeAll { $0.id == text.id }
    }

    /// The system's paste button: to what is there already it is added, so nothing the person typed is lost.
    func paste(_ text: String) {
        let clean = SessionText.clean(text)
        draft += (draft.isEmpty || draft.last?.isWhitespace == true ? "" : "\n") + clean
    }

    var canSend: Bool { takesText && sending?.state != .underWay && SessionText.refusal(SessionText.clean(draft)) == nil }

    /// The extension's host has the connection, and sends it. Tried again, a text keeps its id: when only the answer was lost, the supporter sees it once.
    func sendText() {
        guard canSend, let bridge, let viewer else { return }
        let clean = SessionText.clean(draft)
        var text = SessionText(text: clean, session: "", viewer: viewer, at: clock())
        if let before = sending, case .failed = before.state, before.text.text == clean, before.text.viewer == viewer { text.id = before.text.id }
        sending = Sending(text: text)
        bridge.outgoing = text
        Bridge.post(.sendText)
    }

    /// What became of it: the supporter's program has it, somebody refused it, or nobody has said anything for too long. The answer can still come after that.
    private func hear(_ host: HostStatus) {
        guard var now = sending, now.state != .arrived else { return }
        if let sent = host.sent, sent.id == now.text.id, sent.state != .underWay {
            // tried again: the refusal of the first try is still in the status until the extension has read the second one
            if sent.state == .refused, isJustSent(now) { return }
            now.state = sent.state == .received ? .arrived : .failed(sent.reason)
        } else if now.state == .underWay, abs(clock().timeIntervalSince(now.text.at)) >= SessionText.answerTime {
            now.state = .failed(nil)
        }
        guard now != sending else { return }
        sending = now
        // unless the person has gone on writing meanwhile
        if now.state == .arrived, SessionText.clean(draft) == now.text.text { draft = "" }
    }

    private func isJustSent(_ now: Sending) -> Bool { now.state == .underWay && bridge?.outgoing?.id == now.text.id }

    /// What the page says below the field.
    var sendLine: (text: String, isProblem: Bool)? {
        let clean = SessionText.clean(draft)
        if SessionText.refusal(clean) == SessionText.tooLong {
            return (String(localized: "This text is too long. You can send up to \(SessionText.maxLength) characters."), true)
        }
        switch sending?.state {
        case .underWay: return (String(localized: "Sending …"), false)
        case .arrived where draft.isEmpty: return (String(localized: "The text has arrived."), false)
        case .failed(SessionText.tooMany) where sending?.text.text == clean:
            return (String(localized: "Those were too many texts at once. Wait a minute, then tap “Send” again."), true)
        case .failed where sending?.text.text == clean: return (String(localized: "The text has not arrived. Tap “Send” again."), true)
        default: return nil
        }
    }

    /// What the person can do when the server turned them away. A broadcast that runs stays with its server: it has to end first, until then nothing else would work.
    enum FailedStep { case stopSharing, tryAgain }
    var failedStep: FailedStep { isSharing ? .stopSharing : .tryAgain }

    func stopSharing() {
        served = true
        stoppedHere = true
        watching = nil
        expected = nil
        bridge?.revoke()
        Bridge.post(.stop)
    }

    /// Whether a new password is offered: the broadcast keeps the one it started with, and whoever asks or was allowed would be thrown out - the app's host connects anew.
    var offersNewPassword: Bool { !isSharing && question == nil && allowedViewer == nil }

    func newPassword() {
        guard offersNewPassword else { return }
        password = DeskHandshake.newPassword()
        writeConfig()
        // the app's host checks the new one
        stopAppHost()
        startAppHost()
    }

    /// Why the page has no card: the server's refusal. Nil without one.
    var refusal: String? { if case .failed(let word) = phase { AppModel.explain(word, invited: target?.code != nil) } else { nil } }

    /// What the server's word for a refusal means. `invited`: they came with a link, so a new one may help.
    static func explain(_ word: String, invited: Bool = false) -> String {
        switch word {
        case QuickDeskHost.noDeskServer:
            // nobody typed an address here (Typed.unanswered is for those). And the server can be fine: the sign-in page of a hotel's network answers for every one
            return invited ? String(localized: "No QuickDesk server answers at this address. Check your internet connection, or ask your support for a new link.")
                : String(localized: "No QuickDesk server answers at this address. Check your internet connection, or ask your support for help.")
        case "quickdesk_off": return String(localized: "QuickDesk is switched off on this server. Ask your support for another way.")
        case "invite_required": return String(localized: "This server only accepts QuickDesk with an invitation. Ask your support for an invitation link.")
        case "invite_unknown": return String(localized: "This link is unknown or no longer valid. Ask your support for a new one.")
        // the operator stopped this firm, perhaps because it abused QuickDesk: a warning, as on the PC
        case "organisation_blocked":
            return String(localized: "The operator of this server has blocked this access. Don’t share your screen with anyone before you have talked to your support.")
        default: return String(localized: "The server does not accept QuickDesk. Ask your support for help.")
        }
    }
}

#if DEBUG
/// For the screenshot tour (scripts/build.sh screenshots): QuickDesk as it looks with a server, a supporter and a broadcast, without any of them.
extension AppModel {
    /// QUICKDESK_DEMO=<state> shows it, made up: nothing connects, nothing is shared, iOS asks nothing.
    static let demoState = ProcessInfo.processInfo.environment["QUICKDESK_DEMO"]
    /// QUICKDESK_DEMO_NAME=<name> calls the supporter and the server so, and the server of a link has a long address: where long names stand.
    private static let demoName = ProcessInfo.processInfo.environment["QUICKDESK_DEMO_NAME"]

    static func demo(_ state: String) -> AppModel {
        let model = AppModel(bridge: nil, notifications: Notifications(status: { .authorized }, ask: {}, post: { _, _ in }, remove: { _ in }))
        let viewer = demoName ?? "Anna Berger", id = "123456789", password = "Ab3xYz"
        // what a server or a supporter says is in their language: the pictures of the App Store need it in both
        let isEnglish = Bundle.main.preferredLocalizations.first == "en"
        func said(_ german: String, _ english: String) -> String { isEnglish ? english : german }
        let server = QuickDeskTarget(server: QuickDeskTarget.masterURL)
        let support = URL(string: demoName == nil ? said("https://hilfe.example.com", "https://help.example.com") : "https://fernwartung.verwaltung.example.com")!
        func host(_ phase: HostStatus.Phase, _ problem: String? = nil, viewer: String? = nil, takesText: Bool? = nil) -> HostStatus {
            HostStatus(phase: phase, problem: problem, viewer: viewer, takesText: takesText)
        }
        func text(_ words: String) -> SessionText { SessionText(text: words, session: "demo", viewer: viewer) }
        // a broadcast says every few seconds that it lives
        Timer.scheduledTimer(withTimeInterval: HostStatus.heartbeatEvery, repeats: true) { [weak model] _ in
            Task { @MainActor in model?.status?.heartbeat = Date() }
        }
        func ready(_ target: QuickDeskTarget, _ app: HostStatus?, sharing: HostStatus? = nil, id: String?) {
            (model.target, model.password, model.deskId) = (target, password, id)
            (model.appStatus, model.status, model.everOnline) = (app, sharing, id != nil)
            model.phase = sharing == nil ? .ready : .sharing
        }
        switch state {
        case "connecting":
            ready(server, nil, id: nil)
            model.phase = .preparing
        case "ready":
            ready(server, host(.online), id: id)
        case "return":
            model.previous = (server, password)
        case "invited":
            ready(QuickDeskTarget(server: support, invite: "K7Q2"), host(.online), id: id)
            model.serverName = demoName ?? "Musterhaus IT"
            model.brand = try? JSONDecoder().decode(DeskBrand.self, from: Data("""
                {"designId": "demo", "version": 1, "name": "\(said("Fernhilfe Musterhaus", "Musterhaus Support"))", "organisation": "Musterhaus IT GmbH",
                 "accent": {"light": "#0F6E84", "dark": "#F5C400"}, "welcome": "\(said("Willkommen bei der Fernhilfe von Musterhaus IT.", "Welcome to the support of Musterhaus IT."))",
                 "note": "\(said("Sie erreichen uns montags bis freitags von 8 bis 18 Uhr.", "You can reach us Monday to Friday from 8 am to 6 pm."))",
                 "questionNote": "\(said("Wir rufen Sie vorher immer an.", "We always call you first."))",
                 "contact": {"phone": "+49 40 123456", "email": "\(said("hilfe", "help"))@example.com", "web": "https://example.com"}}
                """.utf8))
        case "question":
            ready(server, host(.online), id: id)
            model.question = DeskQuestion(session: "demo", viewer: viewer, server: "Musterhaus IT", address: demoName == nil ? "desk.matcloud.info" : support.host,
                                          invited: false, askedAt: Date())
        case "allowed":
            ready(server, host(.online), id: id)
            model.allowedViewer = viewer
        case "allowed-lost":
            ready(server, host(.reconnecting), id: id)
            model.allowedViewer = viewer
        case "sharing":
            ready(server, nil, sharing: host(.online), id: id)
        case "expected":
            ready(server, nil, sharing: host(.reconnecting), id: id)
            model.expected = viewer
        case "watched":
            ready(server, nil, sharing: host(.online, viewer: viewer), id: id)
        case "text":
            ready(server, nil, sharing: host(.online, viewer: viewer, takesText: true), id: id)
            model.texts = [text(support.absoluteString + "/vpn"), text(said("Lizenzschlüssel:\nMUSTER-4711-ABCD-0815", "Licence key:\nSAMPLE-4711-ABCD-0815"))]
        case "text-long":
            ready(server, host(.online), id: id)
            model.texts = [text((1...30).map { "\($0). Öffnen Sie die Einstellungen und tippen Sie auf „Allgemein“." }.joined(separator: "\n"))]
        case "text-sent":
            ready(server, nil, sharing: host(.online, viewer: viewer, takesText: true), id: id)
            model.sending = Sending(text: text("x"), state: .arrived)
        case "text-failed":
            ready(server, nil, sharing: host(.online, viewer: viewer, takesText: true), id: id)
            model.draft = "Fehler 0x80070005: Zugriff verweigert.\nDie Datei „Rechnung 2026-118.pdf“ konnte nicht geöffnet werden."
            model.sending = Sending(text: text(model.draft), state: .failed(nil))
        case "silent":
            ready(server, nil, sharing: host(.online), id: id)
            model.notificationsOff = true
        case "supporter-left":
            ready(server, nil, sharing: host(.online), id: id)
            model.problem = isGone(viewer)
        case "sharing-ended":
            ready(server, host(.online), id: id)
            model.problem = sharingHasEnded
        case "unreachable":
            ready(QuickDeskTarget(server: support), host(.reconnecting, QuickDeskHost.unreachable), id: nil)
        case "own-network":
            ready(QuickDeskTarget(server: URL(string: "https://192.168.178.20")!), host(.reconnecting, QuickDeskHost.unreachable), id: nil)
        case "not-secure":
            ready(QuickDeskTarget(server: support), host(.reconnecting, QuickDeskHost.notSecure), id: nil)
        case "lost":
            ready(server, host(.reconnecting, QuickDeskHost.unreachable), id: id)
            model.wasAway = true
        case "busy":
            ready(QuickDeskTarget(server: support, invite: "K7Q2"), host(.reconnecting, "too_many_hosts"), id: nil)
        case "nowhere":
            ready(QuickDeskTarget(server: support, invite: "K7Q2"), nil, id: nil)
            model.phase = .failed(QuickDeskHost.noDeskServer)
        case "blocked":
            ready(QuickDeskTarget(server: support, invite: "K7Q2"), nil, id: nil)
            model.phase = .failed("organisation_blocked")
        case "refused":
            ready(QuickDeskTarget(server: support, invite: "K7Q2"), nil, sharing: host(.failed, "invite_unknown"), id: id)
            model.phase = .failed("invite_unknown")
        case "broken":
            if let link = URL(string: "quickdesk://open/!!") { model.open(link) }
        default:
            break
        }
        return model
    }
}
#endif

/// How the supporter is called where the person reads it. A server that names nobody makes "?" of them (DeskHandshake): in a sentence that looks like a mistake.
enum ViewerName {
    static func known(_ name: String) -> String? { name.isEmpty || name == "?" ? nil : name }
    static func shown(_ name: String) -> String { known(name) ?? String(localized: "Someone") }
}

/// QuickDesk's notifications as iOS has them. The tests have their own: the system asks in a window no test can answer.
struct Notifications {
    var status: () async -> UNAuthorizationStatus
    var ask: () async -> Void
    /// Shows one: its identifier and its text.
    var post: (String, String) -> Void
    /// Takes one away that was shown, by its identifier: it is out of date.
    var remove: (String) -> Void

    static let system = Notifications(
        status: { await UNUserNotificationCenter.current().notificationSettings().authorizationStatus },
        ask: { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) },
        post: { identifier, text in
            let content = UNMutableNotificationContent()
            content.title = "QuickDesk"
            content.body = text
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        },
        remove: { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [$0]) })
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
