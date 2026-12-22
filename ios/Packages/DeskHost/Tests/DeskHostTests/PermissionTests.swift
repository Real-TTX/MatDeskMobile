import XCTest
@testable import DeskHost

/// Who may watch (docs/CONCEPT.md › 2): the person's yes for exactly this session, on this device - what it opens, how long it counts and what ends it.
final class PermissionTests: XCTestCase {
    private typealias Sent = HandshakeTests.Sent
    private var folder: URL!
    private var bridge: Bridge!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        bridge = Bridge(folder: folder)
    }

    override func tearDown() {
        bridge = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func hello(_ session: String = "session-1", invite: Bool = true) -> AgentFrame {
        .event("desk.hello", ["session": session, "viewer": "Max Muster", "server": "Support", "inviteOwner": invite, "mode": "view"])
    }

    private func bye(_ session: String = "session-1") -> AgentFrame { .event("desk.bye", ["session": session]) }

    // ---- the files the app and the extension share ----

    /// The heartbeat has read the state and is slow to write it down; meanwhile Anna is let in. What the app reads in the end is that she watches.
    func testAHeartbeatNeverPutsAnOlderStateOverANewerOne() {
        let writer = StatusWriter(bridge), state = NSLock()
        var viewer: String?
        let hasRead = expectation(description: "the heartbeat has read the state"), isWritten = expectation(description: "and has written it")
        DispatchQueue.global().async {
            writer.write {
                let read = HostStatus(phase: .online, viewer: state.withLock { viewer })
                hasRead.fulfill()
                Thread.sleep(forTimeInterval: 0.2)
                return read
            }
            isWritten.fulfill()
        }
        wait(for: [hasRead], timeout: 5)
        state.withLock { viewer = "Anna" }
        writer.write { HostStatus(phase: .online, viewer: state.withLock { viewer }) }
        wait(for: [isWritten], timeout: 5)
        XCTAssertEqual(bridge.status?.viewer, "Anna")
    }

    /// The broadcast is over, and its host only now notices that the connection is gone: the app must not show a sharing that goes on.
    func testAfterTheEndNothingIsWrittenAnyMore() {
        let writer = StatusWriter(bridge)
        writer.write { HostStatus(phase: .online, viewer: "Anna") }
        writer.write { nil }
        XCTAssertEqual(bridge.status?.viewer, "Anna", "a host that is gone says nothing")
        writer.end(HostStatus(phase: .stopped))
        writer.write { HostStatus(phase: .online) }
        XCTAssertEqual(bridge.status?.phase, .stopped)
    }

    func testAnApprovalLetsOneConnectionInAndIsUsedUp() {
        let asked = DeskQuestion(session: "session-2", viewer: "Anna", server: "Support", invited: false, askedAt: Date())
        var other = asked
        other.viewer = "Max"
        bridge.approval = HostApproval(viewer: "Anna")
        XCTAssertFalse(bridge.takeApproval(for: other), "only the viewer the person allowed")
        XCTAssertTrue(bridge.takeApproval(for: asked))
        XCTAssertFalse(bridge.takeApproval(for: asked), "the next connection is asked about, even by the same viewer")
        XCTAssertNil(bridge.approval)
        bridge.approval = HostApproval(viewer: "Anna", until: Date(timeIntervalSinceNow: -1))
        XCTAssertFalse(bridge.takeApproval(for: asked))
        XCTAssertNil(bridge.approval, "an old one is thrown away")
    }

    /// The clock was set back after the yes: nobody knows any more how long ago it was, and it counted for five minutes more than the clock went back.
    func testAnApprovalCountsNoLongerThanItWasGivenFor() {
        let asked = DeskQuestion(session: "session-2", viewer: "Anna", server: "Support", invited: false, askedAt: Date())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let approval = HostApproval(viewer: "Anna", until: now.addingTimeInterval(HostApproval.lasts))
        XCTAssertTrue(approval.approves(asked, now: now))
        XCTAssertTrue(approval.approves(asked, now: now.addingTimeInterval(HostApproval.lasts - 1)))
        XCTAssertFalse(approval.approves(asked, now: now.addingTimeInterval(HostApproval.lasts)))
        XCTAssertFalse(approval.approves(asked, now: now.addingTimeInterval(-3600)))
        bridge.approval = approval
        XCTAssertFalse(bridge.takeApproval(for: asked, now: now.addingTimeInterval(-3600)))
        XCTAssertNil(bridge.approval, "thrown away, else it counted again an hour later")
        // the file keeps whole seconds only
        bridge.approval = HostApproval(viewer: "Anna")
        XCTAssertTrue(bridge.takeApproval(for: asked))
    }

    /// The broadcast ended without a last word (out of memory), and the clock was set back after that: QuickDesk said "sharing" until the clock had caught up, and
    /// "Stop sharing" reached nobody.
    func testAHeartbeatOfTheFutureIsNoSignOfLife() {
        XCTAssertTrue(HostStatus(phase: .online).isAlive)
        XCTAssertFalse(HostStatus(phase: .online, heartbeat: Date(timeIntervalSinceNow: 3600)).isAlive)
        XCTAssertFalse(HostStatus(phase: .online, heartbeat: Date(timeIntervalSinceNow: -60)).isAlive)
        XCTAssertFalse(HostStatus(phase: .stopped).isAlive, "it said so itself")
    }

    func testAnAnswerIsForOneQuestion() {
        bridge.answer = HostAnswer(session: "session-1", allow: true)
        XCTAssertEqual(bridge.takeAnswer(), HostAnswer(session: "session-1", allow: true))
        XCTAssertNil(bridge.takeAnswer())
    }

    func testRevokingTakesEveryPermissionAndNothingElse() {
        bridge.config = configuration()
        bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna")
        bridge.approval = HostApproval(viewer: "Anna")
        bridge.answer = HostAnswer(session: "session-1", allow: true)
        bridge.revoke()
        XCTAssertNil(bridge.allowed)
        XCTAssertNil(bridge.approval)
        XCTAssertNil(bridge.answer)
        XCTAssertNotNil(bridge.config)
    }

    func testAnAllowedSessionIsRememberedForAShortWhile() {
        let now = Date()
        let allowed = AllowedSession(session: "session-1", viewer: "Anna", at: now)
        XCTAssertTrue(allowed.covers("session-1", now: now.addingTimeInterval(AllowedSession.lasts - 1)))
        XCTAssertFalse(allowed.covers("session-1", now: now.addingTimeInterval(AllowedSession.lasts)))
        XCTAssertFalse(allowed.covers("session-1", now: now.addingTimeInterval(-AllowedSession.lasts)), "a clock that was set back does not make it last longer")
        XCTAssertFalse(allowed.covers("session-2", now: now), "one session, not one viewer")
    }

    /// The host that shows the screen renews it every few seconds; the app can take it away between its reading and its writing.
    func testRenewingDoesNotBringAPermissionBack() {
        var allowed = AllowedSession(session: "session-1", viewer: "Anna", at: Date(timeIntervalSince1970: 1_800_000_000))
        bridge.allowed = allowed
        allowed.at += 60
        bridge.renew(allowed)
        XCTAssertEqual(bridge.allowed, allowed)
        bridge.revoke()
        bridge.renew(allowed)
        XCTAssertNil(bridge.allowed)
    }

    /// The broadcast can be started from the Control Centre, without the app: what was written last week is nothing to connect with.
    func testAConfigurationCountsForTwelveHours() {
        var config = configuration()
        XCTAssertTrue(config.isFresh())
        let now = config.written
        XCTAssertTrue(config.isFresh(now: now.addingTimeInterval(HostConfig.lasts - 1)))
        XCTAssertFalse(config.isFresh(now: now.addingTimeInterval(HostConfig.lasts)))
        config.written = now.addingTimeInterval(HostConfig.lasts + 60)
        XCTAssertFalse(config.isFresh(now: now), "written in the future: the clock was set back")
    }

    func testFilesOfTheVersionBeforeAreRead() throws {
        let status = #"{"phase":"online","deskId":"123456789","heartbeat":"2026-12-22T08:00:00Z","question":{"session":"session-1","viewer":"Anna","server":"Support","invited":true,"askedAt":"2026-12-22T08:00:00Z"}}"#
        try Data(status.utf8).write(to: folder.appendingPathComponent("status.json"))
        XCTAssertEqual(bridge.status?.question?.viewer, "Anna")
        XCTAssertNil(bridge.status?.question?.address, "the app then names the server it knows itself")
        try Data("{".utf8).write(to: folder.appendingPathComponent("allowed.json"))
        XCTAssertNil(bridge.allowed, "a broken file allows nothing")
    }

    // ---- the question ----

    /// The connection is read while the person thinks: a bye gets through and takes the question back, a second viewer hears "busy", the next one is taken at once.
    func testTheQuestionDoesNotHoldUpTheConnection() async {
        let sent = Sent(), box = AnswerBox()
        let handshake = DeskHandshake(password: "Ab3xYz", address: "desk.example.com", bridge: bridge, send: { sent.add($0) },
                                      confirm: { await box.wait(for: $0.session, timeout: 5) })
        await handshake.handle(hello())
        XCTAssertEqual(handshake.state.step, .asking)
        XCTAssertEqual(handshake.state.question?.address, "desk.example.com", "the question names the address this host is connected to")
        await handshake.handle(hello("session-2"))
        XCTAssertEqual(sent.last?.text("reason"), "busy")

        await handshake.handle(bye())
        XCTAssertNil(handshake.state.session)
        XCTAssertNil(handshake.state.question)
        let begun = Date()
        await handshake.settled()
        XCTAssertLessThan(Date().timeIntervalSince(begun), 3, "the question is taken back, it does not wait for its time")
        XCTAssertFalse(box.give(HostAnswer(session: "session-1", allow: true)), "a late yes is for nobody")
        XCTAssertEqual(sent.ops, ["desk.denied"], "only the busy one")

        await handshake.handle(hello("session-3", invite: false))
        XCTAssertEqual(sent.last?.op, "desk.auth")
    }

    /// Also when the app does not take the question back in time: a yes counts for the question it was given to, not for one that came later with the same id.
    func testALateYesOpensNothing() async throws {
        let sent = Sent(), first = AnswerBox(), second = AnswerBox()
        let turn = Seen()
        let handshake = DeskHandshake(bridge: bridge, send: { sent.add($0) }, confirm: { asked in
            if turn.online { return await second.wait(for: asked.session, timeout: 5) }
            turn.online = true
            // a task of its own does not hear that the question was taken back
            return await Task { await first.wait(for: asked.session, timeout: 5) }.value
        })
        await handshake.handle(hello())
        try await until("the first question") { turn.online }
        await handshake.handle(bye())
        await handshake.handle(hello())
        XCTAssertEqual(handshake.state.step, .asking)
        try await until("the late yes") { first.give(HostAnswer(session: "session-1", allow: true)) }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(handshake.state.step, .asking, "the second question is still open")
        XCTAssertNil(bridge.allowed)
        XCTAssertFalse(sent.ops.contains("desk.accepted"))
        try await until("the answer") { second.give(HostAnswer(session: "session-1", allow: true)) }
        await handshake.settled()
        XCTAssertEqual(handshake.acceptedSession, "session-1")
    }

    // ---- the permission ----

    func testTheYesIsWrittenDownBeforeTheViewerHearsOfIt() async {
        let bridge = self.bridge!
        let seen = Seen()
        let handshake = DeskHandshake(bridge: bridge, send: { frame in if frame.op == "desk.accepted" { seen.problem = bridge.allowed?.session } }, confirm: { _ in true })
        await handshake.handle(hello())
        await handshake.settled()
        XCTAssertEqual(seen.problem, "session-1", "from then on the server may move the session to the other host")
        XCTAssertEqual(bridge.allowed?.viewer, "Max Muster")
        await handshake.handle(bye("session-9"))
        await handshake.handle(.event("desk.bye", [:]))
        XCTAssertEqual(handshake.acceptedSession, "session-1", "the bye of another session, or of none, ends nothing")
        XCTAssertNotNil(bridge.allowed)
    }

    func testANoIsNotRemembered() async {
        let handshake = DeskHandshake(bridge: bridge, send: { _ in }, confirm: { _ in false })
        await handshake.handle(hello())
        await handshake.settled()
        XCTAssertNil(bridge.allowed)
        XCTAssertFalse(handshake.adopt(session: "session-1"))
    }

    /// A supporter was allowed, their connection was lost, they ask again, and this time the person says no: with what was left of the yes, whoever had just been turned
    /// away came in with their next connection, without a question.
    func testANoTakesBackAnEarlierYesToTheSamePerson() async {
        let handshake = DeskHandshake(bridge: bridge, send: { _ in }, confirm: { _ in false })
        bridge.approval = HostApproval(viewer: "Max Muster")
        bridge.allowed = AllowedSession(session: "session-0", viewer: "Max Muster")
        await handshake.handle(hello())
        await handshake.settled()
        XCTAssertNil(bridge.approval)
        XCTAssertFalse(handshake.adopt(session: "session-0"), "nor can the server bring them back")
        bridge.approval = HostApproval(viewer: "Anna")
        bridge.allowed = AllowedSession(session: "session-0", viewer: "Anna")
        await handshake.handle(hello("session-2"))
        await handshake.settled()
        XCTAssertEqual(bridge.approval?.viewer, "Anna", "Max Muster was turned away, not she")
        XCTAssertTrue(handshake.adopt(session: "session-0"))
    }

    /// The connection breaks while the person is asked. Nobody said no: a yes from before still lets the supporter in when the broadcast takes over.
    func testAQuestionThatWasTakenBackIsNoNo() async {
        let box = AnswerBox()
        let handshake = DeskHandshake(bridge: bridge, send: { _ in }, confirm: { await box.wait(for: $0.session, timeout: 5) })
        bridge.approval = HostApproval(viewer: "Max Muster")
        await handshake.handle(hello())
        XCTAssertEqual(handshake.state.step, .asking)
        handshake.bye(nil)
        await handshake.settled()
        XCTAssertNotNil(bridge.approval)
    }

    func testThePermissionOutlivesABrokenConnectionButNotTheViewer() async {
        let handshake = DeskHandshake(bridge: bridge, send: { _ in }, confirm: { _ in true })
        await handshake.handle(hello())
        await handshake.settled()
        handshake.bye(nil)
        XCTAssertNil(handshake.acceptedSession, "nobody is there")
        XCTAssertTrue(handshake.adopt(session: "session-1"), "the server brings the session back with the next connection")
        XCTAssertEqual(handshake.acceptedSession, "session-1")
        handshake.bye(nil)
        await handshake.handle(bye())
        XCTAssertFalse(handshake.adopt(session: "session-1"), "the viewer left meanwhile")
        XCTAssertNil(handshake.acceptedSession)
    }

    /// With the yes the app also writes an approval down, for a server that ends the session when the broadcast connects. Whoever hung up while iOS was counting down to the
    /// broadcast, or anybody with that name, came in again with it, without a question.
    func testTheApprovalGoesWithTheViewerToo() async {
        for isConnected in [true, false] {
            let handshake = DeskHandshake(bridge: bridge, send: { _ in }, confirm: { _ in true })
            await handshake.handle(hello())
            await handshake.settled()
            bridge.approval = HostApproval(viewer: "Max Muster")
            await handshake.handle(bye("session-9"))
            XCTAssertNotNil(bridge.approval, "somebody else hung up")
            if !isConnected { handshake.bye(nil) }
            XCTAssertNotNil(bridge.approval, "an older server only breaks the connection off when the broadcast takes over")
            await handshake.handle(bye())
            XCTAssertNil(bridge.approval, "connected: \(isConnected)")
            XCTAssertNil(bridge.allowed)
        }
        let handshake = DeskHandshake(bridge: bridge, send: { _ in }, confirm: { _ in true })
        bridge.approval = HostApproval(viewer: "Anna")
        await handshake.handle(hello())
        await handshake.settled()
        await handshake.handle(bye())
        XCTAssertEqual(bridge.approval?.viewer, "Anna", "Max Muster hung up, not she")
    }

    /// The viewer hangs up in the moment the person taps "Allow": what the app wrote down with this yes is for nobody.
    func testALateYesLeavesNoApprovalBehind() async throws {
        let box = AnswerBox()
        let handshake = DeskHandshake(bridge: bridge, send: { _ in }, confirm: { asked in
            // a task of its own does not hear that the question was taken back
            await Task { await box.wait(for: asked.session, timeout: 5) }.value
        })
        await handshake.handle(hello())
        await handshake.handle(bye())
        bridge.approval = HostApproval(viewer: "Max Muster")
        try await until("the late yes") { box.give(HostAnswer(session: "session-1", allow: true)) }
        await handshake.settled()
        XCTAssertNil(bridge.approval)
        XCTAssertNil(bridge.allowed)
    }

    func testOnlyAFreshPermissionOfThisSessionTakesASessionOver() {
        let handshake = DeskHandshake(bridge: bridge, send: { _ in }, confirm: { _ in true })
        XCTAssertFalse(handshake.adopt(session: "session-1"), "nobody was asked")
        bridge.allowed = AllowedSession(session: "session-2", viewer: "Anna")
        XCTAssertFalse(handshake.adopt(session: "session-1"), "another session was allowed")
        bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna", at: Date(timeIntervalSinceNow: -AllowedSession.lasts - 1))
        XCTAssertFalse(handshake.adopt(session: "session-1"), "too long ago")
        XCTAssertNil(handshake.state.session)
        bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna")
        bridge.approval = HostApproval(viewer: "Anna")
        XCTAssertTrue(handshake.adopt(session: "session-1"))
        XCTAssertEqual(handshake.state.viewer, "Anna")
        XCTAssertNil(bridge.approval, "the session moved: its viewer needs no second way in")
        let alone = DeskHandshake(send: { _ in }, confirm: { _ in true })
        XCTAssertFalse(alone.adopt(session: "session-1"), "without the device's memory nothing is taken over")
    }

    func testEndingTakesThePermissionWhateverTheStep() async {
        let box = AnswerBox()
        let handshake = DeskHandshake(bridge: bridge, send: { _ in }, confirm: { await box.wait(for: $0.session, timeout: 5) })
        // while the connection is broken: nobody is there, but the server would bring the session back
        bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna")
        bridge.approval = HostApproval(viewer: "Anna")
        XCTAssertNil(handshake.end())
        XCTAssertNil(bridge.allowed)
        XCTAssertNil(bridge.approval)
        // while the person is asked
        await handshake.handle(hello())
        let asked = handshake.end()
        XCTAssertEqual(asked?.session, "session-1")
        XCTAssertEqual(asked?.accepted, false)
        await handshake.settled()
        // while the viewer watches
        bridge.allowed = AllowedSession(session: "session-2", viewer: "Anna")
        XCTAssertTrue(handshake.adopt(session: "session-2"))
        let watched = handshake.end()
        XCTAssertEqual(watched?.session, "session-2")
        XCTAssertEqual(watched?.accepted, true)
        XCTAssertFalse(handshake.adopt(session: "session-2"))
    }

    /// The app ends a session by taking the permission away. When its knock does not reach the extension, the extension finds out by looking.
    func testARunningSessionLooksWhetherItIsStillAllowed() async {
        let now = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let handshake = DeskHandshake(bridge: bridge, send: { _ in }, confirm: { _ in true }, clock: { now.value })
        XCTAssertNil(handshake.hold(), "nobody is there")
        await handshake.handle(hello())
        await handshake.settled()
        for _ in 0..<30 {
            now.value += AllowedSession.renewedEvery
            XCTAssertNil(handshake.hold())
        }
        XCTAssertEqual(bridge.allowed?.at, now.value, "a long session stays allowed: its connection can break at any time")
        let changed = Seen()
        handshake.changed = { changed.online = true }
        bridge.revoke()
        XCTAssertEqual(handshake.hold(), "session-1")
        XCTAssertNil(handshake.acceptedSession)
        XCTAssertTrue(changed.online)
        XCTAssertNil(handshake.hold(), "said once")
    }

    // ---- the host: the picture ----

    private func configuration() -> HostConfig {
        HostConfig(target: QuickDeskTarget(server: URL(string: "https://desk.example.invalid")!), deviceName: "iPhone", device: "phone", version: "0", password: "Ab3xYz",
                   pcKey: nil, registration: nil, screen: PixelSize(width: 320, height: 640))
    }

    private func makeHost(_ sent: Sent) -> QuickDeskHost {
        let host = QuickDeskHost(config: configuration(), role: .broadcast, bridge: bridge) { _ in true }
        host.outlet = { sent.add($0) }
        return host
    }

    private func handover(_ session: String = "session-1", viewer: String = "Anna") -> AgentFrame {
        .event("desk.handover", ["session": session, "viewer": viewer, "mode": "view", "screen": ["picture": "h264", "quality": "auto", "maxWidth": 2560]])
    }

    private var open: AgentFrame {
        AgentFrame(id: 3, kind: "req", op: "screen.open", data: ["session": "session-1", "picture": "h264", "quality": "auto", "maxWidth": 2560])
    }

    func testTheServerAloneCannotHaveTheScreenShown() async throws {
        let sent = Sent()
        let host = makeHost(sent)
        await host.handle(handover())
        XCTAssertEqual(sent.ops, ["screen.ended"], "its viewer hears that it is over")
        XCTAssertEqual(sent.last?.text("session"), "session-1")
        XCTAssertNil(host.status.viewer)
        host.submit(try picture(320, 640), orientation: .up)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(sent.ops, ["screen.ended"])
        await host.handle(open)
        XCTAssertNotNil(sent.last?.error, "nor by opening the screen without a session")
    }

    func testAnAllowedSessionIsTakenOverUnderTheNameThePersonRead() async throws {
        bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna (Support)")
        let sent = Sent()
        let host = makeHost(sent)
        await host.handle(handover(viewer: "Somebody else"))
        XCTAssertEqual(host.status.viewer, "Anna (Support)")
        XCTAssertEqual(sent.ops, ["screen.desk.features"])
        host.submit(try picture(320, 640), orientation: .up)
        try await until("the picture") { sent.ops.contains("screen.video") }
    }

    /// The server brings a session back with the screen.open it began with. What the viewer chose since counts - until they open their screen anew.
    func testWhatTheViewerChoseCountsWhenTheSessionComesBack() async throws {
        bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna")
        let sent = Sent()
        let host = makeHost(sent)
        func width(_ what: String) async throws -> Int? {
            let before = sent.ops.count
            host.submit(try picture(320, 640), orientation: .up)
            // it is still owed when the one before was just going out
            try await until(what) { host.refresh(); return sent.ops[before...].contains("screen.video") }
            return sent.frames.last { $0.op == "screen.video" }?.int("width")
        }
        await host.handle(handover())
        let full = try await width("the picture as it was opened")
        XCTAssertEqual(full, 320)
        await host.handle(.event("screen.config", ["session": "session-1", "quality": "low"]))
        for time in ["first", "second"] {
            host.handshake.bye(nil)
            await host.handle(handover())
            let chosen = try await width("the picture after the \(time) break")
            XCTAssertEqual(chosen, 160, "\(time) break")
        }
        await host.handle(open)
        host.handshake.bye(nil)
        await host.handle(handover())
        let anew = try await width("the picture of the new screen")
        XCTAssertEqual(anew, 320)
    }

    func testEndingHoldsWhateverTheServerSaysAfterwards() async throws {
        let sent = Sent()
        let host = makeHost(sent)
        await host.handle(hello())
        await host.handshake.settled()
        await host.handle(open)
        host.submit(try picture(320, 640), orientation: .up)
        try await until("a picture") { sent.ops.contains("screen.video") }

        // the word to the viewer hangs on a dead connection, and the next picture is just being made
        host.outlet = { frame in
            if frame.op == "screen.ended" { try? await Task.sleep(nanoseconds: 300_000_000) }
            sent.add(frame)
        }
        host.submit(try picture(320, 640), orientation: .up)
        host.endSession()
        XCTAssertNil(host.status.viewer, "over at once, before the viewer heard of it")
        XCTAssertNil(bridge.allowed)
        let before = sent.ops.count
        for _ in 0..<10 {
            host.submit(try picture(320, 640), orientation: .up)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try await until("the word") { sent.ops.count > before }
        XCTAssertEqual(Array(sent.ops[before...]), ["screen.ended"], "no picture after it")

        await host.handle(handover())
        XCTAssertNil(host.status.viewer, "the server missed the word and brings the session back")
        XCTAssertEqual(sent.ops.last, "screen.ended")
    }

    func testASessionThatWasOnlyAskedAboutIsDeclined() async throws {
        for endsSharing in [false, true] {
            let sent = Sent(), box = AnswerBox()
            let host = QuickDeskHost(config: configuration(), role: .app, bridge: bridge) { await box.wait(for: $0.session, timeout: 5) }
            host.outlet = { sent.add($0) }
            await host.handle(hello())
            XCTAssertNotNil(host.status.question)
            if endsSharing { host.endSharing() } else { host.endSession() }
            XCTAssertNil(host.status.question)
            if endsSharing { XCTAssertEqual(sent.ops, ["desk.denied"], "the connection closes in the next moment") }
            try await until("the word") { sent.ops == ["desk.denied"] }
            XCTAssertEqual(sent.last?.text("reason"), "declined")
        }
    }

    /// The sharing ends while the connection is dead: the word goes nowhere, and nobody waits for that - least of all the picture and the permission.
    func testTheEndOfTheSharingDoesNotWaitForADeadConnection() async throws {
        let bridge = self.bridge!, sent = Sent()
        bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna")
        let host = makeHost(sent)
        await host.handle(handover())
        host.outlet = { word in
            if bridge.allowed == nil { sent.add(word) }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
        let begun = Date()
        host.endSharing(within: 0.2)
        XCTAssertLessThan(Date().timeIntervalSince(begun), 3)
        XCTAssertNil(host.status.viewer)
        host.endSharing(within: 60)
        XCTAssertLessThan(Date().timeIntervalSince(begun), 3, "nobody is there any more: nothing to wait for")
        try await until("the word, with the permission gone before it") { sent.ops.last == "screen.ended" }
    }

    /// The word that the session is over was on its way already when the sharing ended as well: said by `hold`, which had found the end in the app a moment before, or by
    /// "End" right before "Stop sharing". Nobody was there any more, so nobody waited for it: it was cut off with the connection, and the supporter read that this broke.
    func testTheEndOfTheSharingWaitsForAWordOnItsWay() async throws {
        let bridge = self.bridge!
        let ways: [(String, @Sendable (QuickDeskHost) -> Void)] = [
            ("ended in the app", { host in
                bridge.revoke()
                Task { await host.hold() }
            }),
            ("ended here", { $0.endSession() }),
        ]
        for (name, ends) in ways {
            bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna")
            let sent = Sent()
            let host = makeHost(sent)
            await host.handle(handover())
            XCTAssertEqual(host.status.viewer, "Anna", name)
            host.outlet = { word in
                // a slow line
                try? await Task.sleep(nanoseconds: 300_000_000)
                sent.add(word)
            }
            ends(host)
            try await until("the end of the session") { host.status.viewer == nil }
            host.endSharing()
            XCTAssertEqual(sent.ops.last, "screen.ended", name)
        }
    }

    /// The same for a no: "Decline", and "Stop sharing" right after it.
    func testTheEndOfTheSharingWaitsForANoOnItsWay() async throws {
        let sent = Sent(), begun = Sent(), box = AnswerBox()
        let host = QuickDeskHost(config: configuration(), role: .broadcast, bridge: bridge) { await box.wait(for: $0.session, timeout: 5) }
        host.outlet = { word in
            begun.add(word)
            try? await Task.sleep(nanoseconds: 300_000_000)
            sent.add(word)
        }
        await host.handle(hello())
        try await until("the wait for the answer") { box.give(HostAnswer(session: "session-1", allow: false)) }
        try await until("the no on its way") { begun.ops == ["desk.denied"] }
        host.endSharing()
        XCTAssertEqual(sent.ops, ["desk.denied"])
    }

    func testThePictureStopsWhenTheAppTookThePermissionAway() async throws {
        let sent = Sent()
        let host = makeHost(sent)
        await host.handle(hello())
        await host.handshake.settled()
        await host.handle(open)
        await host.hold()
        XCTAssertEqual(host.status.viewer, "Max Muster")
        bridge.revoke()
        await host.hold()
        XCTAssertNil(host.status.viewer)
        XCTAssertEqual(sent.ops.last, "screen.ended")
        host.submit(try picture(320, 640), orientation: .up)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(sent.ops.last, "screen.ended")
    }
}

final class AnswerBoxTests: XCTestCase {
    func testAnAnswerIsForTheSessionThatWaits() async throws {
        let box = AnswerBox()
        let answer = Task { await box.wait(for: "session-1", timeout: 5) }
        XCTAssertFalse(box.give(HostAnswer(session: "session-2", allow: true)))
        try await until("the wait") { box.give(HostAnswer(session: "session-1", allow: true)) }
        let allowed = await answer.value
        XCTAssertTrue(allowed)
        XCTAssertFalse(box.give(HostAnswer(session: "session-1", allow: true)), "once")
    }

    func testNoAnswerWithinTheTimeIsNo() async {
        let allowed = await AnswerBox().wait(for: "session-1", timeout: 0.05)
        XCTAssertFalse(allowed)
    }

    func testAQuestionThatIsTakenBackIsNo() async throws {
        let box = AnswerBox()
        let over = HandshakeTests.Sent()
        box.over = { over.add(.event($0, [:])) }
        let waiting = Task { await box.wait(for: "session-1", timeout: 60) }
        try await Task.sleep(nanoseconds: 50_000_000)
        waiting.cancel()
        let allowed = await waiting.value
        XCTAssertFalse(allowed)
        XCTAssertEqual(over.ops, ["session-1"], "its notification can go")
        // before it even waits
        let late = Task { () -> Bool in
            try? await Task.sleep(nanoseconds: 50_000_000)
            return await box.wait(for: "session-1", timeout: 60)
        }
        late.cancel()
        let lateAllowed = await late.value
        XCTAssertFalse(lateAllowed)
        let closed = Task { await box.wait(for: "session-1", timeout: 60) }
        try await until("the end of the wait") {
            box.cancelAll()
            return over.ops.count == 3
        }
        let closedAllowed = await closed.value
        XCTAssertFalse(closedAllowed)
    }

    /// The same session asks again (the connection broke while the person was asked): the wait before is over, and its time does not run on for the new one.
    func testANewQuestionOfTheSessionReplacesTheOneBefore() async throws {
        let box = AnswerBox()
        let first = Task { await box.wait(for: "session-1", timeout: 0.3) }
        try await Task.sleep(nanoseconds: 100_000_000)
        let second = Task { await box.wait(for: "session-1", timeout: 60) }
        let firstAllowed = await first.value
        XCTAssertFalse(firstAllowed)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertTrue(box.give(HostAnswer(session: "session-1", allow: true)), "still open after the time of the first one")
        let secondAllowed = await second.value
        XCTAssertTrue(secondAllowed)
    }
}
