import DeskHost
import Network
import UserNotifications
import XCTest
@testable import QuickDesk

/// What the app does with a link, an address, a question and the person's yes: HTTP answers from `StubHTTP`, the socket from `SmallDeskServer` on this machine. Ports 1
/// and 2 are servers whose socket nobody opens.
@MainActor
final class AppModelTests: XCTestCase {
    private var folder: URL!
    private var bridge: Bridge!
    private var models: [AppModel] = []
    private var servers: [SmallDeskServer] = []
    /// What iOS says about notifications, and how often it was asked for them; the person's answer is `answers`.
    private var notifications = (status: UNAuthorizationStatus.authorized, asked: 0, answers: UNAuthorizationStatus.authorized)
    private var shown = ShownNotifications()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        bridge = Bridge(folder: folder)
        StubHTTP.reset()
        notifications = (.authorized, 0, .authorized)
        shown = ShownNotifications()
    }

    override func tearDown() async throws {
        for model in models { model.stopAppHost() }
        for server in servers { server.stop() }
        models = []
        servers = []
        bridge = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeModel(clock: @escaping () -> Date = { Date() }) -> AppModel {
        let shown = self.shown
        let system = Notifications(
            status: { @MainActor in self.notifications.status },
            ask: { @MainActor in
                self.notifications.asked += 1
                self.notifications.status = self.notifications.answers
            },
            post: { shown.post($0, $1) },
            remove: { shown.remove($0) })
        let model = AppModel(bridge: bridge, session: StubHTTP.session, notifications: system, clock: clock)
        models.append(model)
        return model
    }

    private func link(_ port: Int) -> URL { QuickDeskTarget(server: URL(string: "http://127.0.0.1:\(port)")!, invite: "K7Q2").appLink! }

    private func configuration(_ port: Int, age: TimeInterval) -> HostConfig {
        HostConfig(target: QuickDeskTarget(server: URL(string: "http://127.0.0.1:\(port)")!, invite: "K7Q2"), deviceName: "iPhone", device: "phone", version: "0.1.0",
                   password: "Ab3xYz", pcKey: nil, registration: QuickRegistration(deskId: "123456789", attachToken: "mdq_test", expiresIfIdle: 120),
                   screen: PixelSize(width: 1320, height: 2868), written: Date(timeIntervalSinceNow: -age))
    }

    private func until(_ what: String, seconds: Double = 12, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { throw NSError(domain: "AppModelTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "no \(what) within \(seconds) s"]) }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func pause(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    private func serve() async throws -> SmallDeskServer {
        let server = try SmallDeskServer()
        servers.append(server)
        let ready = expectation(description: "the desk server listens")
        server.start { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 5)
        StubHTTP.set(server.port, .init())
        return server
    }

    /// QuickDesk with this server's link, online, and Anna's question on the screen.
    private func asked(by server: SmallDeskServer) async throws -> AppModel {
        let model = makeModel()
        model.open(link(server.port))
        // the host is online as soon as its hello is out; the server can ask once it has read it
        try await until("the connection") { model.isOnline && server.hosts == 1 }
        server.ask("session-1", viewer: "Anna")
        try await until("the question") { model.question != nil }
        return model
    }

    private func answer(_ model: AppModel, _ allow: Bool) {
        if let question = model.question { model.answer(allow, to: question) } else { XCTFail("no question") }
    }

    // ---- where to connect ----

    /// "Other address" while the server is still answering (that can take half a minute), whatever it was asked: what it says then is of no interest any more.
    func testAnotherAddressWhileConnectingIsNotOvertaken() async throws {
        for server in [StubHTTP.Server(takes: 0.2), .init(refusal: "quickdesk_off", takes: 0.2), .init(works: false, takes: 0.2)] {
            // under way: whether it has a design, its name, the registration
            for request in 1...3 {
                StubHTTP.reset()
                StubHTTP.set(1, server)
                let model = makeModel()
                model.open(link(1))
                XCTAssertEqual(model.phase, .preparing)
                try await until("request \(request)") { StubHTTP.requests(1) >= request }
                model.changeServer()
                XCTAssertEqual(model.phase, .needAddress)
                try await pause(0.7)
                XCTAssertEqual(model.phase, .needAddress, "request \(request) of \(server)")
                XCTAssertNil(model.target)
                XCTAssertNil(model.deskId)
                XCTAssertNil(model.serverName)
                XCTAssertNil(model.brand)
                XCTAssertNil(bridge.config)
            }
        }
    }

    func testTheServerBeforeLeavesNothingBehind() async throws {
        // under way at the first one: whether it has a design, the design, its name, the registration
        for request in 1...4 {
            StubHTTP.reset()
            StubHTTP.set(1, .init(name: "First", brand: "First IT", refusal: "quickdesk_off", takes: 0.2))
            StubHTTP.set(2, .init(name: "Second", deskId: "222222222", takes: 0.1))
            let model = makeModel()
            model.open(link(1))
            try await until("request \(request)") { StubHTTP.requests(1) >= request }
            model.open(link(2))
            try await until("the second server") { model.phase != .preparing }
            XCTAssertEqual(model.deskId, "222222222", "not before the second one answered (request \(request))")
            try await pause(0.7)
            XCTAssertEqual(model.phase, .ready, "the first one's refusal comes late (request \(request))")
            XCTAssertEqual(model.target?.server.port, 2)
            XCTAssertEqual(model.serverName, "Second")
            XCTAssertNil(model.brand, "the first one's design as well")
            XCTAssertEqual(bridge.config?.registration?.deskId, "222222222")
            model.changeServer()
        }
    }

    /// The support says "tap the link again": password, ID, and an open question stay.
    func testTheSameLinkOnceMoreChangesNothing() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        let password = model.password, question = model.question
        XCTAssertEqual(question?.address, "127.0.0.1", "the question names the server the host that asks is connected to")
        model.open(link(server.port))
        try await pause(0.5)
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.password, password)
        XCTAssertEqual(model.deskId, "111111111")
        XCTAssertEqual(model.question, question)
        XCTAssertEqual(StubHTTP.registrations(server.port), 1)
        answer(model, true)
        try await until("the yes") { server.ops.contains("desk.accepted") }
        XCTAssertEqual(server.hosts, 1, "one connection all the time")
    }

    func testTheSameLinkWhileSharingChangesNothing() async throws {
        bridge.config = configuration(1, age: 60)
        bridge.status = HostStatus(phase: .online, deskId: "123456789")
        let model = makeModel()
        model.open(link(1))
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.phase, .sharing)
        XCTAssertEqual(model.password, "Ab3xYz")
        XCTAssertEqual(StubHTTP.registrations(1), 0)
    }

    func testTheSameLinkAfterARefusalTriesAgain() async throws {
        StubHTTP.set(1, .init(refusal: "invite_unknown"))
        let model = makeModel()
        model.open(link(1))
        try await until("the refusal") { model.phase == .failed("invite_unknown") }
        StubHTTP.set(1, .init())
        model.open(link(1))
        try await until("the ID") { model.phase == .ready }
    }

    /// The broadcast's host stays with its server: another one in the app would show an ID and ask questions that are not its own.
    func testWhileSharingTheServerStays() async throws {
        bridge.config = configuration(1, age: 60)
        bridge.status = HostStatus(phase: .online, deskId: "123456789")
        let model = makeModel()
        let ways: [(String, () -> Void)] = [
            ("another link", { model.open(self.link(2)) }),
            ("a typed address", { XCTAssertTrue(model.use(typed: "http://127.0.0.1:2")) }),
            ("the MatDesk server", { model.useMaster() }),
        ]
        for (way, take) in ways {
            take()
            XCTAssertNotNil(model.problem, way)
            XCTAssertEqual(model.target?.server.port, 1, way)
            XCTAssertEqual(bridge.config?.target.server.port, 1, way)
        }
        model.changeServer()
        XCTAssertEqual(model.target?.server.port, 1)
        XCTAssertEqual(StubHTTP.registrations(2), 0)
    }

    // ---- what the person types or pastes ----

    /// The person has the right link in their hand but can only copy it: a chat shows quickdesk:// as plain text, and what a support has at hand is often the page for the
    /// PC. That one counted as the address of a server, and QuickDesk tried to connect for ever.
    func testAPastedLinkCountsLikeATappedOne() async throws {
        let links = [
            link(1).absoluteString: QuickDeskTarget(server: URL(string: "http://127.0.0.1:1")!, invite: "K7Q2"),
            "https://127.0.0.1:1/q/K7Q2M8PX4R": QuickDeskTarget(server: URL(string: "https://127.0.0.1:1")!, link: "K7Q2M8PX4R"),
            "https://127.0.0.1:1/desk/quick/K7Q2/windows": QuickDeskTarget(server: URL(string: "https://127.0.0.1:1")!, invite: "K7Q2"),
            // many chats only copy a message as a whole
            "Hallo, hier der Link: \(link(1).absoluteString).": QuickDeskTarget(server: URL(string: "http://127.0.0.1:1")!, invite: "K7Q2"),
        ]
        for (text, target) in links {
            StubHTTP.reset()
            StubHTTP.set(1, .init())
            let model = makeModel()
            XCTAssertTrue(model.use(typed: " \(text)\n"), text)
            XCTAssertEqual(model.target, target, text)
            try await until("the ID") { model.phase == .ready && model.deskId != nil }
            XCTAssertEqual(StubHTTP.registrations(1), 1, text)
            model.changeServer()
        }
    }

    /// An address is asked first who is there; meanwhile the form stays, with the word that it is being checked.
    func testATypedAddressIsAskedFirst() async throws {
        StubHTTP.set(1, .init(takes: 0.1))
        let model = makeModel()
        XCTAssertTrue(model.use(typed: "http://127.0.0.1:1"))
        XCTAssertEqual(model.typed, .checking)
        XCTAssertEqual(model.phase, .needAddress)
        XCTAssertNil(model.target)
        try await until("the ID") { model.phase == .ready && model.deskId != nil }
        XCTAssertEqual(model.typed, .nothing)
        XCTAssertEqual(model.target, QuickDeskTarget(server: URL(string: "http://127.0.0.1:1")!))
    }

    /// A typo: a website answers, or nobody. The person hears it at the field, instead of waiting for ever, and the website hears nothing about this device. A server iOS does
    /// not trust is no typo: only the support can do something about it.
    func testATypedAddressWithoutADeskServerIsSaidAtTheField() async throws {
        let servers: [(StubHTTP.Server, AppModel.Typed)] = [
            (.init(isDeskServer: false), .unanswered), (.init(works: false), .unanswered), (.init(isSecure: false), .notSecure),
        ]
        for (server, said) in servers {
            StubHTTP.reset()
            StubHTTP.set(1, server)
            let model = makeModel()
            XCTAssertTrue(model.use(typed: "http://127.0.0.1:1"))
            try await until("the answer") { model.typed == said }
            XCTAssertEqual(model.phase, .needAddress)
            XCTAssertNil(model.target)
            XCTAssertNil(bridge.config)
            XCTAssertEqual(StubHTTP.registrations(1), 0, "the name of the device and the invitation are only for a desk server")
            model.typesOn()
            XCTAssertEqual(model.typed, .nothing, "the person is correcting it")
        }
    }

    /// It answers, only not now: no typo, so the card with its status takes over.
    func testATypedServerThatIsBusyCounts() async throws {
        StubHTTP.set(1, .init(isBusy: true))
        let model = makeModel()
        XCTAssertTrue(model.use(typed: "http://127.0.0.1:1"))
        try await until("the card") { model.phase == .ready && model.appStatus?.phase == .reconnecting }
        XCTAssertNil(model.deskId, "so the card shows no password and no button that shares")
    }

    /// Not all of a link was copied: "neither a link nor an address" left the person looking at what they took for a link.
    func testWhatIsNeitherALinkNorAnAddressIsSaid() {
        let model = makeModel()
        for (text, said) in [("kein server", AppModel.Typed.invalid), ("quickdesk://open/abc", .cut), ("Hier: https://desk.example.com/q/K7Q2M8", .cut)] {
            XCTAssertFalse(model.use(typed: text), text)
            XCTAssertEqual(model.typed, said, text)
            model.typesOn()
            XCTAssertEqual(model.typed, .nothing)
        }
        XCTAssertEqual(model.phase, .needAddress)
    }

    func testWhatIsSaidAtTheFieldHasASentenceForEveryCause() {
        XCTAssertNil(AppModel.Typed.nothing.line)
        let causes: [AppModel.Typed] = [.invalid, .cut, .checking, .unanswered, .ownNetwork, .notSecure]
        XCTAssertEqual(Set(causes.compactMap { $0.line }).count, causes.count)
    }

    /// The person sees the typo while the address is still being checked, or a link brings QuickDesk to the front: the check is over.
    func testACheckThatIsOverTakenChangesNothing() async throws {
        StubHTTP.set(1, .init(takes: 0.3))
        StubHTTP.set(2, .init(deskId: "222222222"))
        let model = makeModel()
        model.use(typed: "http://127.0.0.1:1")
        try await until("the request") { StubHTTP.requests(1) == 1 }
        model.typesOn()
        XCTAssertEqual(model.typed, .nothing)
        try await pause(0.6)
        XCTAssertEqual(model.phase, .needAddress)
        model.use(typed: "http://127.0.0.1:1")
        try await until("the next request") { StubHTTP.requests(1) == 2 }
        model.open(link(2))
        try await until("the ID") { model.phase == .ready }
        try await pause(0.6)
        XCTAssertEqual(model.target?.server.port, 2)
        XCTAssertEqual(model.deskId, "222222222")
        XCTAssertEqual(StubHTTP.registrations(1), 0)
    }

    /// In the own network iOS asks the person for it and refuses every request until they have answered: that is no typo yet. Anywhere else it is one at once.
    func testInTheOwnNetworkTheCheckWaitsForThePerson() async throws {
        StubHTTP.set(3, .init(works: false))
        let model = makeModel()
        model.use(typed: "https://desk.example.com:3")
        try await until("the answer", seconds: 1) { model.typed == .unanswered }
        // an address of the own network that leads nowhere: the socket that opens at the end is real
        model.use(typed: "https://127.0.0.2:3")
        try await pause(1.5)
        XCTAssertEqual(model.typed, .checking)
        StubHTTP.set(3, .init())
        try await until("the ID") { model.phase == .ready && model.deskId != nil }
        XCTAssertEqual(model.target?.server.host, "127.0.0.2")
    }

    /// The clock is corrected while the address is being checked: QuickDesk went on asking there until the old time had come again.
    func testACheckEndsThoughTheClockWasSetBack() async throws {
        StubHTTP.set(3, .init(works: false))
        var now = Date()
        let model = makeModel { now }
        model.use(typed: "https://127.0.0.2:3")
        try await until("the first attempt") { StubHTTP.requests(3) > 0 }
        XCTAssertEqual(model.typed, .checking)
        now -= 3600
        // nothing tells QuickDesk whether iOS keeps it out of the own network: the sentence names the place where the person allows it
        try await until("the answer", seconds: 4) { model.typed == .ownNetwork }
    }

    // ---- "Other address", "Cancel", "Try again" ----

    /// One tap too many: ID and password were gone, and whoever came with an invitation had to look for the link again.
    func testCancelLeadsBackToTheServerBefore() async throws {
        let server = try await serve()
        let model = makeModel()
        XCTAssertNil(model.previous)
        model.open(link(server.port))
        try await until("the connection") { model.isOnline }
        let password = model.password
        model.changeServer()
        XCTAssertEqual(model.phase, .needAddress)
        XCTAssertNil(bridge.config, "nobody can share with it meanwhile")
        // a try with another address in between, which nobody answers
        model.use(typed: "http://127.0.0.1:2")
        try await until("the answer") { model.typed == .unanswered }
        XCTAssertEqual(model.previous?.target, QuickDeskTarget(server: URL(string: "http://127.0.0.1:\(server.port)")!, invite: "K7Q2"))
        model.returnToPrevious()
        XCTAssertNil(model.previous)
        try await until("the connection again") { model.isOnline }
        XCTAssertEqual(model.target?.invite, "K7Q2")
        XCTAssertEqual(model.password, password, "the person may have read it out already")
        XCTAssertEqual(bridge.config?.password, password)
    }

    func testAnotherServerGetsAnotherPassword() async throws {
        StubHTTP.set(1, .init())
        StubHTTP.set(2, .init())
        let model = makeModel()
        model.open(link(1))
        try await until("the ID") { model.phase == .ready }
        let password = model.password
        model.changeServer()
        model.open(link(2))
        XCTAssertNil(model.previous, "it is over with the first one")
        XCTAssertNotEqual(model.password, password)
    }

    /// The support has only just switched QuickDesk on: the same server with the same code, without looking for the link again.
    func testTryAgainKeepsTheCodeAndThePassword() async throws {
        StubHTTP.set(1, .init(refusal: "quickdesk_off"))
        let model = makeModel()
        model.open(link(1))
        try await until("the refusal") { model.phase == .failed("quickdesk_off") }
        let password = model.password
        StubHTTP.set(1, .init())
        model.retry()
        try await until("the ID") { model.phase == .ready && model.deskId != nil }
        XCTAssertEqual(model.target?.invite, "K7Q2")
        XCTAssertEqual(model.password, password)
    }

    /// "Other address" and "New password" throw out whoever asks or was allowed, so they are not there then. Else they are, also for whoever came with a link: it was the
    /// wrong one, and as long as its server answered nothing on the page led away from it.
    func testWhatWouldThrowTheSupporterOutIsNotOffered() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        XCTAssertFalse(model.offersOtherAddress)
        XCTAssertFalse(model.offersNewPassword)
        let password = model.password
        answer(model, true)
        try await until("the yes") { server.ops.contains("desk.accepted") }
        XCTAssertFalse(model.offersOtherAddress)
        XCTAssertFalse(model.offersNewPassword)
        model.newPassword()
        XCTAssertEqual(model.password, password)
        XCTAssertEqual(model.allowedViewer, "Anna")
        model.endSession()
        XCTAssertTrue(model.offersNewPassword)
        XCTAssertTrue(model.isOnline)
        XCTAssertTrue(model.offersOtherAddress, "came with a link, and its server is fine")

        // the form for an address is only there without a server
        bridge.config = nil
        let typed = makeModel()
        XCTAssertEqual(typed.phase, .needAddress)
        typed.use(typed: "http://127.0.0.1:\(server.port)")
        try await until("the card") { typed.phase == .ready }
        XCTAssertNil(typed.target?.code)
        XCTAssertTrue(typed.offersOtherAddress)

        StubHTTP.set(1, .init(works: false))
        let unreachable = makeModel()
        unreachable.open(link(1))
        try await until("the first attempt") { unreachable.appStatus?.phase == .reconnecting }
        XCTAssertTrue(unreachable.offersOtherAddress)
        StubHTTP.set(1, .init(refusal: "invite_unknown"))
        try await until("the refusal") { unreachable.phase == .failed("invite_unknown") }
        XCTAssertTrue(unreachable.offersOtherAddress)

        StubHTTP.set(2, .init(isBusy: true))
        let busy = makeModel()
        busy.open(link(2))
        try await until("the word that it is busy") { busy.appStatus?.phase == .reconnecting }
        XCTAssertTrue(busy.offersOtherAddress)
    }

    func testWhileSharingNeitherAddressNorPasswordChange() {
        bridge.config = configuration(1, age: 60)
        bridge.status = HostStatus(phase: .failed, problem: "invite_unknown", deskId: "123456789")
        let model = makeModel()
        XCTAssertFalse(model.offersOtherAddress, "the broadcast stays with its server: “Stop sharing” is there")
        XCTAssertFalse(model.offersNewPassword)
        let password = model.password
        model.retry()
        XCTAssertEqual(model.phase, .failed("invite_unknown"))
        XCTAssertEqual(model.password, password)
    }

    /// A mail program broke the link off: QuickDesk opened and asked for the link the person had just tapped, or did nothing at all.
    func testABrokenLinkIsSaidAndChangesNothing() async throws {
        let broken = try XCTUnwrap(URL(string: "quickdesk://open/!!"))
        let fresh = makeModel()
        XCTAssertFalse(fresh.open(broken))
        XCTAssertNotNil(fresh.problem)
        XCTAssertEqual(fresh.phase, .needAddress)

        let server = try await serve()
        let model = makeModel()
        XCTAssertTrue(model.open(link(server.port)))
        XCTAssertNil(model.problem)
        try await until("the ID") { model.phase == .ready }
        // the tap brought QuickDesk to the front: its connection comes back a moment later
        XCTAssertFalse(model.open(broken))
        let password = model.password
        try await until("the connection") { model.isOnline && server.hosts == 1 }
        try await pause(0.5)
        XCTAssertNotNil(model.problem, "still to be read when the connection is there")
        XCTAssertEqual(model.password, password)
        XCTAssertEqual(model.target?.server.port, server.port)
        XCTAssertEqual(StubHTTP.registrations(server.port), 1)
        server.ask("session-1", viewer: "Anna")
        try await until("the question, without the old hint") { model.question != nil && model.problem == nil }
    }

    /// Why the other link does not count now is still to be read while Anna watches; the next supporter's question makes it old.
    func testAHintGoesWhenSomebodyComes() {
        bridge.config = configuration(1, age: 60)
        bridge.status = HostStatus(phase: .online, deskId: "123456789", viewer: "Anna")
        let model = makeModel()
        model.open(link(2))
        XCTAssertNotNil(model.problem)
        model.scene(active: true)
        XCTAssertNotNil(model.problem, "Anna was there before")
        let ben = DeskQuestion(session: "session-2", viewer: "Ben", server: "Support", address: "127.0.0.1", invited: true, askedAt: Date())
        bridge.status = HostStatus(phase: .online, deskId: "123456789", question: ben)
        model.scene(active: true)
        XCTAssertEqual(model.question?.viewer, "Ben")
        XCTAssertNil(model.problem)
    }

    /// The person allowed Anna and has not shared the screen yet: the app's own host takes her text. In another app a notification says so, without the text (Matgate step 17 C).
    func testATextBeforeTheScreenIsShared() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        answer(model, true)
        try await until("the yes") { server.ops.contains("desk.accepted") }
        server.write("session-1", "https://example.com/vpn")
        try await until("the text") { !model.texts.isEmpty }
        XCTAssertEqual(model.texts.first?.viewer, "Anna")
        XCTAssertNil(shown[AppModel.textIsThere], "QuickDesk is in front and shows it")
        XCTAssertFalse(model.takesText, "first the screen is shared")
        try await until("the answer") { server.ops.contains("desk.textState") }
        if let text = model.texts.first { model.putAway(text) }
        model.scene(active: false)
        server.leave("session-1")
        try await until("the end") { bridge.allowed == nil }
        server.ask("session-2", viewer: "Anna")
        try await until("the question") { model.question != nil }
        answer(model, true)
        try await until("the second yes") { server.ops.filter { $0 == "desk.accepted" }.count == 2 }
        server.write("session-2", "secret")
        try await until("the notification") { shown[AppModel.textIsThere] != nil }
        XCTAssertFalse(try XCTUnwrap(shown[AppModel.textIsThere]).contains("secret"))
        model.scene(active: true)
        XCTAssertNil(shown[AppModel.textIsThere])
    }

    // ---- what the card says about the connection ----

    /// A link whose server is gone, a website answers there: the person hears it, instead of waiting for ever.
    func testALinkWithoutADeskServerIsSaid() async throws {
        StubHTTP.set(1, .init(isDeskServer: false))
        let model = makeModel()
        XCTAssertTrue(model.open(link(1)))
        try await until("the answer") { model.phase == .failed(QuickDeskHost.noDeskServer) }
        XCTAssertEqual(StubHTTP.registrations(1), 0, "the name of the device and the invitation are only for a desk server")
        XCTAssertNil(model.appStatus)
        XCTAssertNil(model.serverName)
        XCTAssertEqual(model.refusal, AppModel.explain(QuickDeskHost.noDeskServer, invited: true))
        XCTAssertNotEqual(model.refusal, AppModel.Typed.unanswered.line, "“Check the address”: they never typed one")
    }

    /// iOS does not trust the certificate of the support's server: "check your internet connection", and no connection would have helped.
    func testAServerIOSDoesNotTrustIsSaidOnTheCard() async throws {
        StubHTTP.set(1, .init(isSecure: false))
        let model = makeModel()
        model.open(link(1))
        try await until("the first attempt") { model.appStatus?.phase == .reconnecting }
        XCTAssertEqual(model.statusLine, AppModel.serverIsNotSecure)
        XCTAssertNil(model.deskId)
    }

    /// iOS does not say that it keeps QuickDesk out of the own network: the card names the place where the person allows it - until that server has answered once.
    func testInTheOwnNetworkTheCardNamesThePermission() async throws {
        let unreachable = HostStatus(phase: .reconnecting, problem: QuickDeskHost.unreachable)
        StubHTTP.set(3, .init(works: false))
        let model = makeModel()
        model.open(try XCTUnwrap(QuickDeskTarget(server: URL(string: "https://127.0.0.2:3")!, invite: "K7Q2").appLink))
        try await until("the first attempt") { model.appStatus?.phase == .reconnecting }
        XCTAssertEqual(model.statusLine, AppModel.statusLine(unreachable, mayBeBlocked: true))
        // now it gives an ID, but nobody opens its socket
        StubHTTP.set(3, .init())
        try await until("the ID") { model.deskId != nil }
        try await until("the next attempt") { model.appStatus?.problem == QuickDeskHost.unreachable }
        XCTAssertEqual(model.statusLine, AppModel.statusLine(unreachable))
    }

    /// The device was offline when it was asked first, and a website answers later: the app's host finds it out.
    func testAnAddressWithoutADeskServerIsSaidAlsoLater() async throws {
        StubHTTP.set(1, .init(works: false))
        let model = makeModel()
        model.open(link(1))
        try await until("the first attempt") { model.appStatus?.phase == .reconnecting }
        XCTAssertFalse(model.everOnline)
        XCTAssertFalse(model.isConnecting, "something is wrong: the page must not look as if it were about to work")
        XCTAssertEqual(model.statusLine, AppModel.statusLine(HostStatus(phase: .reconnecting, problem: QuickDeskHost.unreachable)),
                       "not “the connection was lost”, there never was one")
        StubHTTP.set(1, .init(isDeskServer: false))
        try await until("the answer") { model.phase == .failed(QuickDeskHost.noDeskServer) }
        XCTAssertNil(model.appStatus)
        XCTAssertEqual(StubHTTP.registrations(1), 0, "it hears neither the name of the device nor the invitation")
    }

    func testTheStatusLineSaysWhatIs() {
        func line(_ phase: HostStatus.Phase?, _ problem: String? = nil, invited: Bool = false, sharing: Bool = false, mayBeBlocked: Bool = false) -> String {
            AppModel.statusLine(phase.map { HostStatus(phase: $0, problem: problem) }, invited: invited, sharing: sharing, mayBeBlocked: mayBeBlocked)
        }
        let connecting = line(.starting), broke = line(.reconnecting), ready = line(.online)
        XCTAssertEqual(line(nil), connecting)
        // the next attempt found nobody: that the person's network is gone is the first thing to look at, also when it was there before
        let unreachable = line(.reconnecting, QuickDeskHost.unreachable), blocked = line(.reconnecting, QuickDeskHost.unreachable, mayBeBlocked: true)
        let notSecure = line(.reconnecting, QuickDeskHost.notSecure, mayBeBlocked: true)
        let busy = line(.reconnecting, "too_many_hosts", mayBeBlocked: true)
        XCTAssertEqual(line(.reconnecting, "http_503"), busy, "it answers, only not now")
        // whoever came with a link is in the support's list: "tell your support your ID" contradicted the sentence above it
        let invited = line(.online, invited: true)
        // the same sentence before and after "Share screen": whether the screen is shared was nowhere to be read
        let sharing = line(.online, sharing: true), sharingInvited = line(.online, invited: true, sharing: true)
        for problem in [nil, QuickDeskHost.unreachable, "too_many_hosts"] {
            XCTAssertEqual(line(.reconnecting, problem, invited: true, sharing: true), line(.reconnecting, problem), "without a connection that is what counts")
        }
        XCTAssertEqual(Set([connecting, broke, ready, unreachable, blocked, notSecure, busy, invited, sharing, sharingInvited]).count, 10)
    }

    /// QuickDesk was opened without a network: the server's name and the support's design come as soon as it is connected.
    func testTheNameAndTheDesignComeWithTheConnection() async throws {
        let server = try await serve()
        StubHTTP.set(server.port, .init(brand: "Muster IT", works: false))
        let model = makeModel()
        model.open(link(server.port))
        XCTAssertTrue(model.isConnecting, "nothing is wrong yet, so nothing says “not connected”")
        try await until("the first attempt") { model.appStatus?.phase == .reconnecting }
        XCTAssertFalse(model.isConnecting)
        XCTAssertNil(model.serverName)
        StubHTTP.set(server.port, .init(brand: "Muster IT"))
        try await until("the design") { model.brand?.name == "Muster IT" }
        XCTAssertEqual(model.serverName, "Support")
        XCTAssertTrue(model.isOnline)
        XCTAssertFalse(model.isConnecting)
    }

    /// The broadcast's host was turned away (the server restarted, the invitation has run out): "Other address" does nothing while it runs, so the person can end it.
    func testARefusedBroadcastCanBeEnded() async throws {
        bridge.config = configuration(1, age: 60)
        StubHTTP.set(1, .init(refusal: "invite_unknown"))
        bridge.status = HostStatus(phase: .failed, problem: "invite_unknown", deskId: "123456789")
        let model = makeModel()
        XCTAssertEqual(model.phase, .failed("invite_unknown"))
        XCTAssertEqual(model.failedStep, .stopSharing, "“Try again” does nothing while the broadcast runs")
        let broadcast = Bridge(folder: folder)
        let stopped = expectation(description: "the extension hears it")
        stopped.assertForOverFulfill = false
        broadcast.observe(.stop) { stopped.fulfill() }
        model.stopSharing()
        await fulfillment(of: [stopped], timeout: 5)
        bridge.status = HostStatus(phase: .stopped, problem: "invite_unknown")
        model.scene(active: true)
        XCTAssertEqual(model.failedStep, .tryAgain)
        XCTAssertEqual(model.phase, .failed("invite_unknown"), "the reason stays")
        model.changeServer()
        XCTAssertEqual(model.phase, .needAddress)
    }

    /// The broadcast ended by itself while QuickDesk was not in front: the app's host asks the server and gets the reason. Then nothing else is said about the end: "that also
    /// happens when the screen locks" was not why.
    func testTheReasonIsThereWhenTheBroadcastHasEnded() async throws {
        for wasThere in [false, true] {
            StubHTTP.set(1, .init(refusal: "invite_unknown"))
            var config = configuration(1, age: 60)
            config.registration = nil
            bridge.config = config
            bridge.status = HostStatus(phase: wasThere ? .online : .stopped)
            let model = makeModel()
            bridge.status = HostStatus(phase: .stopped, problem: "invite_unknown")
            model.scene(active: true)
            XCTAssertEqual(model.phase, .ready)
            XCTAssertEqual(model.problem, wasThere ? AppModel.sharingHasEnded : nil)
            try await until("the reason") { model.phase == .failed("invite_unknown") }
            XCTAssertNil(model.problem)
        }
    }

    /// The app's host was turned away, but a broadcast runs all the same (started from the Control Centre, the support allowed it again): the card with "Stop sharing"
    /// belongs to it, and afterwards the app's host connects anew.
    func testARunningBroadcastCountsMoreThanAnOldRefusal() async throws {
        let server = try await serve()
        StubHTTP.set(server.port, .init(works: false))
        let model = makeModel()
        model.open(link(server.port))
        try await until("the first attempt") { model.appStatus?.phase == .reconnecting }
        StubHTTP.set(server.port, .init(refusal: "quickdesk_off"))
        try await until("the refusal") { model.phase == .failed("quickdesk_off") }
        bridge.status = HostStatus(phase: .online, deskId: "123456789")
        model.scene(active: true)
        XCTAssertEqual(model.phase, .sharing)
        StubHTTP.set(server.port, .init())
        bridge.status = HostStatus(phase: .stopped)
        model.scene(active: true)
        XCTAssertEqual(model.phase, .ready)
        try await until("the app's own connection") { model.isOnline && server.hosts == 1 }
    }

    // ---- the help is over ----

    private var nobodyWatches: HostStatus { HostStatus(phase: .online, deskId: "123456789") }
    private var annaWatches: HostStatus { HostStatus(phase: .online, deskId: "123456789", viewer: "Anna") }

    /// Anna hung up while the screen was shared: the red bar was gone, and nobody said that the help is over. Not when only her connection broke, nor when the person ended it.
    func testWhoeverHangsUpWhileTheScreenIsSharedIsNamed() {
        bridge.config = configuration(1, age: 60)
        bridge.status = annaWatches
        var now = Date()
        let model = makeModel { now }
        /// What the page says when this is so for the time after which somebody counts as gone.
        func said(_ status: HostStatus) -> String? {
            for _ in 0..<2 {
                bridge.status = status
                model.scene(active: true)
                now += AppModel.returnsWithin
            }
            return model.problem
        }
        XCTAssertNil(said(annaWatches))
        XCTAssertNil(said(HostStatus(phase: .reconnecting, deskId: "123456789")), "the server brings her back with the next connection")
        bridge.status = nobodyWatches
        model.scene(active: true)
        XCTAssertNil(model.problem, "that takes a moment")
        XCTAssertNil(said(annaWatches))
        XCTAssertEqual(said(nobodyWatches)?.contains("Anna"), true)

        // the next supporter makes it old, and whoever was turned away has not left
        let ben = DeskQuestion(session: "session-2", viewer: "Ben", server: "Support", address: "127.0.0.1", invited: true, askedAt: Date())
        XCTAssertNil(said(HostStatus(phase: .online, deskId: "123456789", question: ben)))
        XCTAssertNil(said(nobodyWatches))

        // "End" and "Stop sharing" are the person's own
        for ends in [model.endSession, model.stopSharing] {
            XCTAssertNil(said(annaWatches))
            ends()
            XCTAssertNil(said(nobodyWatches))
        }
    }

    /// Anna was allowed and hung up while iOS counted down: the person shared the screen with nobody, and only read that they are ready.
    func testWhoeverHangsUpDuringTheCountdownIsNamed() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        answer(model, true)
        XCTAssertEqual(model.allowedViewer, "Anna")
        bridge.status = HostStatus(phase: .starting)
        model.scene(active: true)
        XCTAssertTrue(model.isSharing)
        XCTAssertNil(model.allowedViewer)
        try await until("the word that she is gone") {
            self.bridge.status = self.nobodyWatches
            return model.problem?.contains("Anna") == true
        }
    }

    /// The screen locked, or iOS ended it: QuickDesk showed the card from before, without a word that nobody sees the screen any more. Whoever tapped "Stop sharing" knows it.
    func testTheEndOfTheSharingIsSaidUnlessThePersonEndedItHere() {
        bridge.config = configuration(1, age: 60)
        let model = makeModel()
        for endsHere in [true, false, true] {
            bridge.status = annaWatches
            model.scene(active: true)
            XCTAssertEqual(model.phase, .sharing)
            XCTAssertNil(model.problem, "it runs")
            if endsHere { model.stopSharing() }
            bridge.status = HostStatus(phase: .stopped)
            model.scene(active: true)
            XCTAssertEqual(model.phase, .ready)
            XCTAssertEqual(model.problem, endsHere ? nil : AppModel.sharingHasEnded)
        }
    }

    // ---- notifications ----

    /// iOS asks once ever: not at the first start, when nobody knows what for, but when the support can reach the person.
    func testNotificationsAreAskedForOnceConnected() async throws {
        notifications = (.notDetermined, 0, .denied)
        let server = try await serve()
        let model = makeModel()
        model.scene(active: true)
        try await pause(0.3)
        XCTAssertEqual(notifications.asked, 0, "nothing is connected")
        model.open(link(server.port))
        try await until("the asking") { self.notifications.asked == 1 }
        XCTAssertTrue(model.everOnline)
        try await until("the hint on the card") { model.notificationsOff }
        // the person switched them on in the settings of iOS and comes back
        notifications.status = .authorized
        model.scene(active: true)
        try await until("the end of the hint") { !model.notificationsOff }
        XCTAssertEqual(notifications.asked, 1)
    }

    /// In the background the question is a notification; it goes with the question, whoever ends it.
    func testAQuestionInTheBackgroundIsANotificationAsLongAsItIsOpen() async throws {
        let server = try await serve()
        let model = makeModel()
        model.open(link(server.port))
        try await until("the connection") { model.isOnline && server.hosts == 1 }
        model.scene(active: false)
        server.ask("session-1", viewer: "Anna")
        try await until("the notification") { self.shown["question-session-1"]?.contains("Anna") == true }
        server.leave("session-1")
        try await until("its end") { self.shown["question-session-1"] == nil }
        server.ask("session-2", viewer: "")
        try await until("the next one") { self.shown["question-session-2"] != nil }
        XCTAssertEqual(shown["question-session-2"]?.hasPrefix(ViewerName.shown("?")), true, "the server named nobody")
        model.scene(active: true)
        answer(model, false)
        try await until("its end with the answer") { self.shown["question-session-2"] == nil }
    }

    /// QuickDesk was left before the screen was shared: the person hears that it has to stay open, until they come back.
    func testWhoeverLeavesTooEarlyIsRemindedToStay() async throws {
        let server = try await serve()
        let model = makeModel()
        model.open(link(server.port))
        try await until("the connection") { model.isOnline }
        model.scene(active: false)
        XCTAssertNil(shown[AppModel.keepOpen], "for a moment the connection is held")
        model.letGoInBackground()
        XCTAssertNotNil(shown[AppModel.keepOpen])
        XCTAssertTrue(model.wasAway)
        model.scene(active: true)
        XCTAssertNil(shown[AppModel.keepOpen], "they are back")
        try await until("the connection again") { model.isOnline }
        XCTAssertFalse(model.wasAway)
    }

    /// The help is over: a notification that wants the screen shared would only unsettle the person.
    func testNobodyIsRemindedOnceTheHelpIsOver() async throws {
        let server = try await serve()
        bridge.config = configuration(server.port, age: 60)
        bridge.status = HostStatus(phase: .online, deskId: "123456789", viewer: "Anna")
        let model = makeModel()
        XCTAssertEqual(model.viewer, "Anna")
        bridge.status = HostStatus(phase: .stopped)
        model.scene(active: true)
        try await until("the app's own connection") { model.isOnline }
        model.scene(active: false)
        model.letGoInBackground()
        XCTAssertNil(shown[AppModel.keepOpen])
        XCTAssertFalse(model.wasAway)
        XCTAssertNil(model.appStatus, "the connection is let go all the same")
    }

    func testWhoIsRemindedToStay() {
        XCTAssertTrue(AppModel.remindsToStay(shared: false, served: false, allowed: false), "nobody has seen anything yet")
        XCTAssertFalse(AppModel.remindsToStay(shared: true, served: false, allowed: false))
        XCTAssertFalse(AppModel.remindsToStay(shared: false, served: true, allowed: false), "the help is over")
        XCTAssertTrue(AppModel.remindsToStay(shared: false, served: true, allowed: true), "the next one was allowed and waits for the screen")
    }

    func testTheCardOnlyWarnsWhenNotificationsAreOff() {
        XCTAssertTrue(AppModel.hidesQuestions(.denied))
        XCTAssertFalse(AppModel.hidesQuestions(.authorized))
        XCTAssertFalse(AppModel.hidesQuestions(.notDetermined), "iOS still asks")
    }

    /// While somebody watches nobody is asked about: "stay in QuickDesk" would only have the support look at QuickDesk instead of the app it is about.
    func testTheWarningGoesWhileSomebodyWatches() async throws {
        notifications = (.denied, 0, .denied)
        bridge.config = configuration(1, age: 60)
        bridge.status = HostStatus(phase: .online, deskId: "123456789")
        let model = makeModel()
        model.scene(active: true)
        try await until("the warning") { model.warnsOfMissedQuestions }
        bridge.status = HostStatus(phase: .online, deskId: "123456789", viewer: "Anna")
        model.scene(active: true)
        XCTAssertFalse(model.warnsOfMissedQuestions)
        XCTAssertTrue(model.notificationsOff, "they are still off")
        bridge.status = HostStatus(phase: .online, deskId: "123456789")
        model.scene(active: true)
        XCTAssertTrue(model.warnsOfMissedQuestions, "the next supporter asks")
    }

    // ---- what the last use left behind ----

    /// A broadcast of yesterday evening that still runs: the card with "Stop sharing", not the form for an address.
    func testARunningBroadcastIsShownHoweverOldItsConfigurationIs() {
        bridge.config = configuration(1, age: HostConfig.lasts + 3600)
        bridge.status = HostStatus(phase: .online, deskId: "123456789")
        bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna")
        let model = makeModel()
        XCTAssertEqual(model.phase, .sharing)
        XCTAssertEqual(model.target?.server.port, 1)
        XCTAssertEqual(model.password, "Ab3xYz")
        XCTAssertNotNil(bridge.allowed, "its session goes on")
        bridge.config = nil
        XCTAssertEqual(makeModel().phase, .sharing, "even when nobody knows its server any more")
    }

    func testAnOldConfigurationAndEveryPermissionAreGoneAtTheStart() {
        bridge.config = configuration(1, age: HostConfig.lasts + 60)
        bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna")
        bridge.approval = HostApproval(viewer: "Anna")
        XCTAssertEqual(makeModel().phase, .needAddress)
        XCTAssertNil(bridge.config, "the password and the token as well")
        XCTAssertNil(bridge.allowed)
        XCTAssertNil(bridge.approval)
    }

    /// The extension takes no old configuration; QuickDesk that was open all day has a fresh one all the same.
    func testWhatIsShownStaysFreshForTheExtension() throws {
        bridge.config = configuration(1, age: AppModel.configKept + 60)
        let model = makeModel()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.password, "Ab3xYz")
        XCTAssertLessThan(Date().timeIntervalSince(try XCTUnwrap(bridge.config?.written)), 60)
        XCTAssertEqual(bridge.config?.password, "Ab3xYz")
    }

    /// Written with a clock that was fast and has been corrected since: the extension takes nothing of the future, so every sharing ended at once.
    func testAConfigurationOfTheFutureIsWrittenAnew() throws {
        bridge.config = configuration(1, age: -(AppModel.configKept + 60))
        let model = makeModel()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertLessThan(abs(Date().timeIntervalSince(try XCTUnwrap(bridge.config?.written))), 60)
    }

    func testWhatBecomesOfTheServerWithTime() {
        let now = Date()
        func care(_ hours: Double, used: Double? = nil) -> AppModel.ConfigCare {
            AppModel.care(written: now.addingTimeInterval(-hours * 3600), used: used.map { now.addingTimeInterval(-$0 * 3600) }, now: now)
        }
        XCTAssertEqual(care(0.9), .keep)
        XCTAssertEqual(care(2), .write)
        XCTAssertEqual(care(12), .forget)
        XCTAssertEqual(care(13, used: 0.01), .write, "a broadcast ran until just now")
        XCTAssertEqual(care(13, used: 13), .forget)
        XCTAssertEqual(care(-13), .write, "the clock was set back: that throws nobody out of an open QuickDesk")
    }

    /// iOS does not end an app that is left, it lets it rest, for days even. On Wednesday QuickDesk went on where it was on Monday: with that support's card, the password of
    /// that time, and the device in its list again.
    func testAfterTwelveHoursOfRestTheServerIsForgotten() {
        for leftIt in [false, true] {
            bridge.config = configuration(1, age: 60)
            var now = Date()
            let model = makeModel { now }
            XCTAssertEqual(model.phase, .ready)
            if leftIt {
                model.changeServer()
                XCTAssertNotNil(model.previous)
            }
            now += HostConfig.lasts + 3600
            model.scene(active: true)
            XCTAssertEqual(model.phase, .needAddress)
            XCTAssertNil(model.target)
            XCTAssertNil(model.deskId)
            XCTAssertNil(model.previous, "“Cancel” does not lead back to it either")
            XCTAssertNil(model.appStatus, "not in anybody's list")
            XCTAssertNil(bridge.config)
        }
    }

    /// The link of last time after such a rest: a new start with a password of its own, not "that one is there already".
    func testTheSameLinkAfterTwelveHoursIsANewStart() async throws {
        StubHTTP.set(1, .init())
        bridge.config = configuration(1, age: 60)
        var now = Date()
        let model = makeModel { now }
        now += HostConfig.lasts + 3600
        XCTAssertTrue(model.open(link(1)))
        let password = model.password
        XCTAssertNotEqual(password, "Ab3xYz")
        model.scene(active: true)
        try await until("the ID") { model.phase == .ready && model.deskId == "111111111" }
        model.scene(active: true)
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.password, password)
        XCTAssertEqual(bridge.config?.password, password)
        XCTAssertEqual(StubHTTP.registrations(1), 1)
    }

    /// Shared since yesterday evening, without a look at QuickDesk: that was use as well, so the card is still there when it ends.
    func testTheServerStaysAfterALongBroadcast() throws {
        bridge.config = configuration(1, age: HostConfig.lasts + 3600)
        bridge.status = HostStatus(phase: .online, deskId: "123456789")
        let model = makeModel()
        XCTAssertEqual(model.phase, .sharing)
        bridge.status = HostStatus(phase: .stopped)
        model.scene(active: true)
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.password, "Ab3xYz")
        XCTAssertLessThan(Date().timeIntervalSince(try XCTUnwrap(bridge.config?.written)), 60, "the next broadcast takes it")
    }

    /// The server restarted while the screen was shared, and the broadcast's host got a new token. The next broadcast read the old one, ended up with another ID, and a
    /// supporter allowed in the app never saw a picture.
    func testANewTokenOfTheBroadcastIsForTheNextOneToo() {
        bridge.config = configuration(1, age: 60)
        let renewed = QuickRegistration(deskId: "123456789", attachToken: "mdq_new", expiresIfIdle: 120)
        bridge.status = HostStatus(phase: .online, deskId: "123456789", registration: renewed)
        let model = makeModel()
        XCTAssertEqual(bridge.config?.registration, renewed)
        XCTAssertEqual(bridge.config?.password, "Ab3xYz")
        XCTAssertEqual(bridge.config?.target, model.target)
        XCTAssertEqual(model.target?.invite, "K7Q2")
    }

    // ---- the question and the yes ----

    /// "Your support sees you in their list" is for whoever still waits: with a supporter allowed, the next step has to be the first thing to read.
    func testNobodyWaitsInTheListAnyMoreOnceSomebodyWasAllowed() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        XCTAssertTrue(model.isWaitingInList)
        answer(model, true)
        XCTAssertFalse(model.isWaitingInList)
        bridge.status = HostStatus(phase: .online, deskId: "123456789", viewer: "Anna")
        model.scene(active: true)
        XCTAssertNil(model.allowedViewer)
        XCTAssertFalse(model.isWaitingInList, "she is watching")
        bridge.status = HostStatus(phase: .online, deskId: "123456789")
        model.scene(active: true)
        XCTAssertTrue(model.isWaitingInList, "for the next one")
    }

    func testTheQuestionGoesWithTheSupporter() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        model.question = nil
        try await until("the question again, whoever closed it") { model.question?.viewer == "Anna" }
        server.leave("session-1")
        try await until("the end of the question") { model.question == nil }
        XCTAssertNil(model.allowedViewer)
        server.ask("session-2", viewer: "Ben")
        try await until("the next question") { model.question?.viewer == "Ben" }
        answer(model, false)
        try await until("the no") { server.ops.contains("desk.denied") }
        XCTAssertNil(bridge.approval)
    }

    /// Anna hung up and Ben is asked about in the moment the person taps "Allow": that yes was for Anna.
    func testAYesIsOnlyForTheSupporterThePersonReadAbout() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        let anna = try XCTUnwrap(model.question)
        server.leave("session-1")
        server.ask("session-2", viewer: "Ben")
        try await until("Ben's question") { model.question?.viewer == "Ben" }
        model.answer(true, to: anna)
        try await pause(0.3)
        XCTAssertEqual(model.question?.viewer, "Ben", "still to be answered")
        XCTAssertNil(model.allowedViewer)
        XCTAssertFalse(server.ops.contains("desk.accepted"))
        XCTAssertNil(bridge.allowed)
        XCTAssertNil(bridge.approval)
    }

    /// The supporter hangs up in the very moment the person taps "Allow", before QuickDesk has taken the question away: what was written down with that yes goes again.
    func testAYesThatComesTooLateLeavesNothingBehind() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        let notification = "question-session-1"
        shown.post(notification, "Anna")
        server.leave("session-1")
        // nobody waits for the answer any more, but QuickDesk cannot take the question away yet: that needs the thread this test holds
        let end = Date().addingTimeInterval(5)
        while shown[notification] != nil, Date() < end { usleep(10_000) }
        answer(model, true)
        XCTAssertNil(model.allowedViewer)
        XCTAssertNil(bridge.approval)
        XCTAssertNil(bridge.allowed)
    }

    /// The extension's question stays in its status until it has read the answer: it must not come up again meanwhile, only when the answer did not get there.
    func testAnAnsweredQuestionOfTheExtensionDoesNotComeUpAgain() async throws {
        bridge.config = configuration(1, age: 60)
        let asked = DeskQuestion(session: "session-1", viewer: "Anna", server: "Support", address: "127.0.0.1", invited: true, askedAt: Date())
        bridge.status = HostStatus(phase: .online, deskId: "123456789", question: asked)
        let model = makeModel()
        XCTAssertEqual(model.question?.viewer, "Anna")
        answer(model, true)
        XCTAssertEqual(bridge.answer, HostAnswer(session: "session-1", allow: true))
        model.scene(active: true)
        XCTAssertNil(model.question, "the extension is just reading the answer")
        try await until("the question again: the extension did not get the answer") {
            model.scene(active: true)
            return model.question?.viewer == "Anna"
        }
        answer(model, false)
        var next = asked
        next.session = "session-2"
        next.viewer = "Ben"
        bridge.status = HostStatus(phase: .online, deskId: "123456789", question: next)
        model.scene(active: true)
        XCTAssertEqual(model.question?.viewer, "Ben", "the next supporter's comes at once")
    }

    /// The same after the clock was set back: the question stayed away until the old time had come again, and the supporter waited.
    func testAQuestionComesUpAgainThoughTheClockWasSetBack() {
        bridge.config = configuration(1, age: 60)
        let asked = DeskQuestion(session: "session-1", viewer: "Anna", server: "Support", address: "127.0.0.1", invited: true, askedAt: Date())
        bridge.status = HostStatus(phase: .online, deskId: "123456789", question: asked)
        var now = Date()
        let model = makeModel { now }
        answer(model, true)
        model.scene(active: true)
        XCTAssertNil(model.question, "the extension is just reading the answer")
        now -= 3600
        model.scene(active: true)
        XCTAssertEqual(model.question?.viewer, "Anna")
    }

    /// Anna was allowed, hung up, and is back at once. The person turns her away now, and the card went on asking them to share the screen for her.
    func testANoEndsWhatWasAllowedBefore() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        answer(model, true)
        try await until("the yes") { server.ops.contains("desk.accepted") }
        server.leave("session-1")
        server.ask("session-2", viewer: "Anna")
        try await until("her next question") { model.question?.session == "session-2" }
        XCTAssertEqual(model.allowedViewer, "Anna", "behind the question: only after a moment somebody counts as gone")
        answer(model, false)
        XCTAssertNil(model.allowedViewer)
        try await until("the no") { server.ops.contains("desk.denied") }
        XCTAssertNil(bridge.allowed)
        XCTAssertNil(bridge.approval)
        try await pause(0.5)
        XCTAssertNil(model.allowedViewer)
    }

    /// Allowed, but the supporter hung up before the screen was shared: the card must not go on asking the person to share it, nor may the yes wait for the next one.
    func testTheCardGoesWhenTheAllowedSupporterLeaves() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        answer(model, true)
        XCTAssertEqual(model.allowedViewer, "Anna")
        XCTAssertNotNil(bridge.approval, "for a server that ends the session when the broadcast connects")
        try await until("the yes") { server.ops.contains("desk.accepted") }
        XCTAssertEqual(bridge.allowed?.session, "session-1")
        server.leave("session-1")
        try await until("the end of the card") { model.allowedViewer == nil }
        XCTAssertEqual(model.problem?.contains("Anna"), true)
        XCTAssertNil(bridge.approval)
        XCTAssertNil(bridge.allowed)
    }

    /// Anna hangs up while iOS counts down to the broadcast. The extension lives already, so nobody looks after the card any more - and her next connection, or one with her
    /// name, came in without a question.
    func testWhoeverHangsUpDuringTheCountdownIsAskedAboutAgain() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        answer(model, true)
        try await until("the yes") { server.ops.contains("desk.accepted") }
        XCTAssertNotNil(bridge.approval)
        server.leave("session-1")
        try await until("her bye") { self.bridge.allowed == nil }
        bridge.status = HostStatus(phase: .starting)
        model.scene(active: true)
        XCTAssertTrue(model.isSharing)
        try await until("the end of what the person allowed", seconds: 3) { self.bridge.approval == nil }
    }

    /// The server turns this device away: what the person allowed there is over. Not when a broadcast has taken the session over and the no to the app's host comes late.
    func testARefusalEndsWhatWasAllowedUnlessTheBroadcastHasIt() async throws {
        for hasBroadcast in [false, true] {
            StubHTTP.set(1, .init(works: false))
            let model = makeModel()
            model.open(link(1))
            try await until("the first attempt") { model.appStatus?.phase == .reconnecting }
            bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna")
            bridge.approval = HostApproval(viewer: "Anna")
            let before = StubHTTP.requests(1)
            StubHTTP.set(1, .init(refusal: "invite_unknown", takes: 0.3))
            try await until("the next attempt") { StubHTTP.requests(1) > before }
            if hasBroadcast { bridge.status = HostStatus(phase: .online, deskId: "123456789", viewer: "Anna") }
            try await until("the refusal") { model.appStatus == nil }
            XCTAssertEqual(bridge.allowed == nil, !hasBroadcast)
            XCTAssertEqual(bridge.approval == nil, !hasBroadcast)
        }
    }

    /// The network is gone for longer than the yes counts: the card went on asking the person to share the screen, and the device stayed on until the battery was empty.
    func testTheCardGoesWhenTheConnectionDoesNotComeBack() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        answer(model, true)
        try await until("the yes") { server.ops.contains("desk.accepted") }
        server.stop()
        try await until("the break") { !model.isOnline }
        bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna", at: Date(timeIntervalSinceNow: -AllowedSession.lasts - 60))
        model.scene(active: true)
        XCTAssertEqual(model.allowedViewer, "Anna", "her next connection still comes in")
        bridge.approval = HostApproval(viewer: "Anna", until: Date(timeIntervalSinceNow: -1))
        model.scene(active: true)
        XCTAssertNil(model.allowedViewer)
        XCTAssertEqual(model.problem?.contains("Anna"), true)
        XCTAssertNil(bridge.approval)
        XCTAssertNil(bridge.allowed)
    }

    /// The screen is shared and nobody watches, but Anna's yes still counts: she comes back without a question, so the card must not promise one.
    func testTheCardPromisesAQuestionOnlyWhenOneComes() {
        bridge.config = configuration(1, age: 60)
        bridge.status = nobodyWatches
        var now = Date()
        let model = makeModel { now }
        XCTAssertTrue(model.isSharing)
        XCTAssertNil(model.expected, "whoever comes is asked about")

        let allowed = AllowedSession(session: "session-1", viewer: "Anna")
        bridge.allowed = allowed
        bridge.status = annaWatches
        model.scene(active: true)
        XCTAssertNil(model.expected, "she watches")
        bridge.status = HostStatus(phase: .reconnecting, deskId: "123456789")
        model.scene(active: true)
        XCTAssertEqual(model.expected, "Anna", "the server brings her back with the next connection")

        // online again without her: a moment later her session counts as over, though the file still names it
        bridge.status = nobodyWatches
        model.scene(active: true)
        XCTAssertEqual(model.expected, "Anna", "that takes a moment")
        now += AppModel.returnsWithin
        model.scene(active: true)
        XCTAssertNil(model.expected)

        // a server from before the handover: her next connection comes in, once
        bridge.approval = HostApproval(viewer: "Anna")
        model.scene(active: true)
        XCTAssertEqual(model.expected, "Anna")
        // she hung up (DeskHandshake.bye)
        bridge.revoke()
        model.scene(active: true)
        XCTAssertNil(model.expected)

        // "End" and "Stop sharing" count at once, not with the next look at the files
        for ends in [model.endSession, model.stopSharing] {
            bridge.allowed = allowed
            bridge.status = HostStatus(phase: .reconnecting, deskId: "123456789")
            model.scene(active: true)
            XCTAssertEqual(model.expected, "Anna")
            ends()
            XCTAssertNil(model.expected)
        }
    }

    func testWhenAYesCountsNowhereAnyMore() {
        let now = Date()
        let allowed = AllowedSession(session: "session-1", viewer: "Anna", at: now)
        let approval = HostApproval(viewer: "Anna", until: now.addingTimeInterval(HostApproval.lasts))
        XCTAssertTrue(AppModel.hasExpired(nil, nil, now: now))
        XCTAssertFalse(AppModel.hasExpired(allowed, nil, now: now))
        XCTAssertTrue(AppModel.hasExpired(allowed, nil, now: now.addingTimeInterval(AllowedSession.lasts)))
        XCTAssertFalse(AppModel.hasExpired(allowed, approval, now: now.addingTimeInterval(AllowedSession.lasts)), "the supporter's next connection still comes in")
        XCTAssertTrue(AppModel.hasExpired(allowed, approval, now: now.addingTimeInterval(HostApproval.lasts)))
    }

    /// A broken connection is no leaving: the server brings the session back, nobody is asked again, and the card stays.
    func testTheCardStaysWhenOnlyTheConnectionBroke() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        answer(model, true)
        try await until("the yes") { server.ops.contains("desk.accepted") }
        server.breakOff("session-1", viewer: "Anna")
        try await until("the next connection") { server.hosts == 2 }
        try await pause(AppModel.returnsWithin + 2.5)
        XCTAssertEqual(model.allowedViewer, "Anna")
        XCTAssertNil(model.question)
        XCTAssertFalse(server.ops.contains("screen.ended"))
    }

    /// The extension began and was ended by the system before it had a connection: the session is still the app's, and the person has to see whom it is for.
    func testTheCardComesBackWhenTheBroadcastNeverTookOver() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        answer(model, true)
        try await until("the yes") { server.ops.contains("desk.accepted") }
        bridge.status = HostStatus(phase: .starting)
        try await until("the sharing") { model.phase == .sharing && model.allowedViewer == nil }
        bridge.status = HostStatus(phase: .starting, heartbeat: Date(timeIntervalSinceNow: -60))
        try await until("the card") { model.phase == .ready && model.allowedViewer == "Anna" }
        XCTAssertEqual(server.hosts, 1)
    }

    /// "Do not share" while the connection breaks: the server never heard of it and brings the session back - it stays over.
    func testDoNotShareHolds() async throws {
        let server = try await serve()
        let model = try await asked(by: server)
        answer(model, true)
        try await until("the yes") { server.ops.contains("desk.accepted") }
        server.breakOff("session-1", viewer: "Anna")
        model.endSession()
        XCTAssertNil(model.allowedViewer, "at once")
        XCTAssertNil(bridge.allowed)
        XCTAssertNil(bridge.approval)
        try await until("the next connection") { server.hosts == 2 }
        try await until("the word that it is over") { server.ops.contains("screen.ended") }
        try await pause(0.5)
        XCTAssertNil(model.allowedViewer)
    }

    func testWhenASupporterCountsAsGone() {
        let now = Date(), waiting = HostStatus(phase: .online)
        XCTAssertNil(AppModel.alone(nil, since: now, now: now))
        XCTAssertNil(AppModel.alone(HostStatus(phase: .reconnecting), since: now, now: now), "the connection broke: the server can bring the session back")
        XCTAssertNil(AppModel.alone(HostStatus(phase: .online, viewer: "Anna"), since: now, now: now))
        let since = AppModel.alone(waiting, since: nil, now: now)
        XCTAssertEqual(since, now)
        XCTAssertEqual(AppModel.alone(waiting, since: since, now: now.addingTimeInterval(1)), now)
        XCTAssertFalse(AppModel.hasLeft(aloneSince: nil, now: now))
        XCTAssertFalse(AppModel.hasLeft(aloneSince: now, now: now.addingTimeInterval(AppModel.returnsWithin - 0.1)))
        XCTAssertTrue(AppModel.hasLeft(aloneSince: now, now: now.addingTimeInterval(AppModel.returnsWithin)))
        XCTAssertTrue(AppModel.hasLeft(aloneSince: now, now: now.addingTimeInterval(-3600)), "the clock was set back: the card does not wait until it has caught up")
    }
}

/// The notifications of the tests that are to be seen now, by their identifier: posted and not taken away yet.
private final class ShownNotifications: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String: String] = [:]

    func post(_ identifier: String, _ text: String) { lock.withLock { texts[identifier] = text } }
    func remove(_ identifier: String) { lock.withLock { texts[identifier] = nil } }
    subscript(_ identifier: String) -> String? { lock.withLock { texts[identifier] } }
}

/// The HTTP side of desk servers on this machine, by port, as slow as a test wants it: the info, the registration, the design.
private final class StubHTTP: URLProtocol {
    struct Server {
        var name = "Support"
        /// The name of its design.
        var brand: String?
        var deskId = "111111111"
        /// Its word when it does not take the program.
        var refusal: String?
        /// False: a website is there.
        var isDeskServer = true
        /// False: nothing answers.
        var works = true
        /// False: iOS does not trust its certificate.
        var isSecure = true
        /// It answers, but not now (503).
        var isBusy = false
        /// How long every answer takes.
        var takes: TimeInterval = 0
    }

    private static let lock = NSLock()
    private static var servers: [Int: Server] = [:]
    private static var asked: [Int: Int] = [:]
    private static var registered: [Int: Int] = [:]

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubHTTP.self]
        return URLSession(configuration: configuration)
    }

    static func reset() { lock.withLock { servers = [:]; asked = [:]; registered = [:] } }
    static func set(_ port: Int, _ server: Server) { lock.withLock { servers[port] = server } }
    /// How many requests the server got, whether it answered yet or not.
    static func requests(_ port: Int) -> Int { lock.withLock { asked[port] ?? 0 } }
    static func registrations(_ port: Int) -> Int { lock.withLock { registered[port] ?? 0 } }

    private var isStopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { StubHTTP.lock.withLock { isStopped = true } }

    override func startLoading() {
        let url = request.url!
        let server = StubHTTP.lock.withLock { () -> Server? in
            guard let port = url.port, let server = StubHTTP.servers[port] else { return nil }
            StubHTTP.asked[port, default: 0] += 1
            if url.path == DeskServerAPI.quickPath { StubHTTP.registered[port, default: 0] += 1 }
            return server
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + (server?.takes ?? 0)) { [self] in
            if StubHTTP.lock.withLock({ isStopped }) { return }
            guard let server, server.works, server.isSecure else {
                client?.urlProtocol(self, didFailWithError: URLError(server?.isSecure == false ? .serverCertificateUntrusted : .cannotConnectToHost))
                return
            }
            let (status, answer) = StubHTTP.answer(url.path, server)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: answer)) ?? Data())
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private static func answer(_ path: String, _ server: Server) -> (Int, [String: Any]) {
        guard server.isDeskServer else { return (404, [:]) }
        if server.isBusy { return (503, [:]) }
        switch path {
        case DeskServerAPI.infoPath:
            return (200, ["api": 1, "kind": "desk", "name": server.name, "version": "0.89.0", "quickDesk": true, "features": server.brand == nil ? [] : ["brand"]])
        case DeskServerAPI.quickPath:
            if let refusal = server.refusal { return (403, ["error": refusal]) }
            return (200, ["deskId": server.deskId, "attachToken": "mdq_test", "expiresIfIdle": 120])
        case DeskServerAPI.brandPath:
            return (200, ["designId": "design_1", "version": 1, "name": server.brand ?? ""])
        default:
            return (404, [:])
        }
    }
}

/// The socket side: takes the host's connection, asks for a supporter, and brings an accepted session back after a broken connection, as Matgate's DeskRegistry does.
private final class SmallDeskServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "small-desk-server")
    private let lock = NSLock()
    private var current: NWConnection?
    private var kept: AgentFrame?
    private var said: [String] = []
    private var count = 0

    /// What the host said, on all its connections.
    var ops: [String] { lock.withLock { said } }
    /// How many connections of a host there were.
    var hosts: Int { lock.withLock { count } }
    var port: Int { Int(listener.port?.rawValue ?? 0) }

    init() throws {
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listener = try NWListener(using: parameters, on: .any)
    }

    func start(_ ready: @escaping @Sendable () -> Void) {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(connection)
        }
        listener.stateUpdateHandler = { if case .ready = $0 { ready() } }
        listener.start(queue: queue)
    }

    func stop() {
        listener.cancel()
        lock.withLock { current }?.cancel()
    }

    func ask(_ session: String, viewer: String) {
        say(.event("desk.hello", ["session": session, "viewer": viewer, "server": "Support", "inviteOwner": true]))
    }

    func write(_ session: String, _ text: String) { say(.event("desk.text", ["session": session, "id": "t1", "text": text])) }

    /// The supporter hangs up.
    func leave(_ session: String) { say(.event("desk.bye", ["session": session])) }

    /// The connection breaks without a word; the server keeps this session for the next one.
    func breakOff(_ session: String, viewer: String) {
        let connection = lock.withLock { () -> NWConnection? in
            kept = .event("desk.handover", ["session": session, "viewer": viewer, "mode": "view"])
            return current
        }
        connection?.cancel()
    }

    private func say(_ frame: AgentFrame) {
        guard let connection = lock.withLock({ current }) else { XCTFail("no host to say \(frame.op) to"); return }
        let context = NWConnection.ContentContext(identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
        connection.send(content: AgentWire.encode(frame), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil, let data else { return }
            if let frame = try? AgentWire.decode(data) { self.handle(frame, connection) }
            self.receive(connection)
        }
    }

    private func handle(_ frame: AgentFrame, _ connection: NWConnection) {
        guard frame.op == "hello" else {
            lock.withLock { said.append(frame.op) }
            return
        }
        let session = lock.withLock { () -> AgentFrame? in
            current = connection
            count += 1
            defer { kept = nil }
            return kept
        }
        if let session { say(session) }
    }
}
