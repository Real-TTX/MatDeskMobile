import DeskHost
import MatKit
import SwiftUI
import UIKit
import UserNotifications

/// What QuickDesk shows and does (the window of the desktop's QuickDesk, MatDeskDesktop `src/QuickDesk`): where it connects (a link `quickdesk://open/<code>`, else the
/// master server or an address the person types - not remembered beyond this use), the ID and the password, the question and the red bar. The connection itself is
/// the broadcast extension's while the person shares the screen; before that the app registers only, so the ID can be told at once.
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

    private let bridge = Bridge()
    private var registration: QuickRegistration?
    private var pcKey: String?
    private var poll: Timer?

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
        target = nil
        brand = nil
        logo = nil
        registration = nil
        deskId = nil
        bridge?.config = nil
        phase = .needAddress
    }

    private func start(_ found: QuickDeskTarget) {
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
        } catch RegistrationError.refused(let word) {
            phase = .failed(word)
        } catch {
            // not reachable now: the extension registers itself when the sharing starts
            phase = .ready
            problem = String(localized: "The server cannot be reached right now. Check the internet connection; QuickDesk tries again when you start sharing.")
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

    // ---- the sharing ----

    var isSharing: Bool { status?.isAlive == true }
    var viewer: String? { isSharing ? status?.viewer : nil }

    private func readStatus() {
        guard let bridge else { return }
        let read = bridge.status
        status = read
        if let read, read.isAlive {
            if let id = read.deskId { deskId = id }
            if let registered = read.registration { registration = registered }
            if case .failed = phase {} else if target != nil { phase = .sharing }
            if read.phase == .failed, let word = read.problem { phase = .failed(word) }
            // the open question, once; it goes when it is answered or void
            if let asked = read.question, question?.session != asked.session { question = asked }
            if read.question == nil { question = nil }
        } else {
            if phase == .sharing { phase = target == nil ? .needAddress : .ready }
            question = nil
        }
    }

    func answer(_ allow: Bool) {
        guard let asked = question else { return }
        bridge?.answer = HostAnswer(session: asked.session, allow: allow)
        Bridge.post(.answer)
        question = nil
    }

    func endSession() { Bridge.post(.endSession) }

    func stopSharing() { Bridge.post(.stop) }

    /// A new password (only before the sharing; during it the extension has the one it started with).
    func newPassword() {
        guard !isSharing else { return }
        password = DeskHandshake.newPassword()
        writeConfig()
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
