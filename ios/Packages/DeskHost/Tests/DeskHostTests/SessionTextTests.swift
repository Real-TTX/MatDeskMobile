import XCTest
@testable import DeskHost

/// Texts between the supporter and the person (Matgate step 17 C): only in the accepted session, kept for the page until the person puts them away, shown once.
final class SessionTextTests: XCTestCase {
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

    // ---- what a text may be ----

    /// The same vectors as Matgate's `A_text_is_cleaned_to_what_one_reads` (tests/unit/Desk.Tests/DeskEndpointTests.Text.cs): the server and this host have to agree.
    func testATextIsCleanedAsMatgateDoesIt() {
        let vectors = [
            ("plain", "plain"),
            ("one\r\ntwo\rthree\nfour", "one\ntwo\nthree\nfour"),
            ("\r\n\r\n", "\n\n"),
            ("\r\r\n\n", "\n\n\n"),
            ("tab\tstays", "tab\tstays"),
            ("bell\u{07}, escape\u{1B}[31m, delete\u{7F}, next line\u{85}", "bell, escape[31m, delete, next line"),
            ("moc.\u{202E}elpmaxe\u{202C}", "moc.elpmaxe"),
            ("\u{2066}isolated\u{2069}", "isolated"),
            ("Grüße 👩‍👩‍👧 €", "Grüße 👩‍👩‍👧 €"),
            ("", ""),
        ]
        for (text, clean) in vectors { XCTAssertEqual(Array(SessionText.clean(text).unicodeScalars), Array(clean.unicodeScalars), text.debugDescription) }
    }

    func testWhatIsNotTaken() {
        XCTAssertEqual(SessionText.refusal(""), "empty")
        XCTAssertEqual(SessionText.refusal(" \n\t "), "empty")
        XCTAssertNil(SessionText.refusal(String(repeating: "a", count: 10_000)))
        XCTAssertEqual(SessionText.refusal(String(repeating: "a", count: 10_001)), "too_long")
        // one character of Swift, two of C# and JavaScript
        XCTAssertNil(SessionText.refusal(String(repeating: "😀", count: 5_000)))
        XCTAssertEqual(SessionText.refusal(String(repeating: "😀", count: 5_001)), "too_long")
    }

    /// The id becomes a file's name.
    func testAnIdLeadsNowhere() {
        for id in ["a", UUID().uuidString, UUID().uuidString.lowercased(), String(repeating: "x", count: 64)] { XCTAssertTrue(SessionText.isId(id), id) }
        for id in ["", "../config", "a/b", "a.b", "ä", "a b", "a\n", String(repeating: "x", count: 65)] { XCTAssertFalse(SessionText.isId(id), id) }
        bridge.config = configuration()
        XCTAssertFalse(bridge.keep(SessionText(id: "../config", text: "x", session: "session-1", viewer: "Anna")))
        bridge.removeText("/../config")
        XCTAssertNotNil(bridge.config)
    }

    // ---- the files the app and the extension share ----

    func testTextsStayUntilTheyArePutAway() {
        let now = Date()
        for number in 1...3 { XCTAssertTrue(bridge.keep(SessionText(id: "t\(number)", text: "text \(number)", session: "session-1", viewer: "Anna", at: now + Double(number) / 100))) }
        XCTAssertEqual(bridge.texts.map(\.text), ["text 3", "text 2", "text 1"], "the newest first, also within one second")
        bridge.removeText("t2")
        XCTAssertEqual(bridge.texts.map(\.id), ["t3", "t1"])
        bridge.revoke()
        XCTAssertEqual(bridge.texts.count, 2, "the session is over; the licence key is still needed")
        XCTAssertTrue(bridge.keep(SessionText(id: "t4", text: "text 4", session: "session-2", viewer: "Max")))
        bridge.forgetTexts(except: "Max")
        XCTAssertEqual(bridge.texts.map(\.id), ["t4"], "Max does not see on the page what Anna wrote")
        bridge.forgetTexts()
        XCTAssertEqual(bridge.texts, [])
    }

    func testOnlyTheNewestTextsAreKeptAndNoneOfTheLastUse() {
        let now = Date()
        XCTAssertTrue(bridge.keep(SessionText(id: "old", text: "old", session: "session-0", viewer: "Anna", at: now - HostConfig.lasts - 60)))
        XCTAssertEqual(bridge.texts, [], "twelve hours old")
        for number in 0..<(SessionText.kept + 3) { XCTAssertTrue(bridge.keep(SessionText(id: "t\(number)", text: "x", session: "session-1", viewer: "Anna", at: now + Double(number)))) }
        XCTAssertEqual(bridge.texts.count, SessionText.kept)
        XCTAssertEqual(bridge.texts.last?.id, "t3")
    }

    func testATextOnItsWayIsTakenOnceAndGoesWithThePermission() {
        let text = SessionText(text: "4711", session: "", viewer: "Anna")
        bridge.outgoing = text
        XCTAssertEqual(bridge.takeOutgoing(), text)
        XCTAssertNil(bridge.takeOutgoing())
        bridge.outgoing = text
        bridge.revoke()
        XCTAssertNil(bridge.takeOutgoing(), "nobody is there any more")
    }

    /// QuickDesk was updated while a status of the version before lay in the folder.
    func testAStatusWithoutTextsIsStillRead() throws {
        try Data(#"{"phase":"online","viewer":"Anna","heartbeat":"2026-12-24T00:00:00Z"}"#.utf8).write(to: folder.appendingPathComponent("status.json"))
        XCTAssertEqual(bridge.status?.viewer, "Anna")
        XCTAssertNil(bridge.status?.takesText)
    }

    // ---- the supporter sends one ----

    func testATextOfTheSupporterIsShownOnceAndAnswered() async {
        let sent = Sent(), heard = Sent()
        let host = makeHost(sent)
        host.textCame = { heard.add(.event($0)) }
        await accept(host)
        await host.handle(text("t1", "key:\r\nABC"))
        XCTAssertEqual(sent.last, .event("desk.textState", ["session": "session-1", "id": "t1", "state": "received"]))
        XCTAssertEqual(bridge.texts.map(\.text), ["key:\nABC"])
        XCTAssertEqual(bridge.texts.first?.viewer, "Anna")
        XCTAssertEqual(heard.ops, ["Anna"])
        // the answer was lost, and the person has put it away meanwhile
        bridge.removeText("t1")
        await host.handle(text("t1", "key:\r\nABC"))
        XCTAssertEqual(sent.last?.text("state"), "received")
        XCTAssertEqual(bridge.texts, [])
        XCTAssertEqual(heard.ops, ["Anna"], "and it is not announced again")
    }

    func testOnlyInTheAcceptedSession() async {
        let sent = Sent()
        let host = makeHost(sent)
        await host.handle(text("t1", "nobody was let in"))
        await accept(host)
        await host.handle(text("t2", "of somebody else", session: "session-2"))
        await host.handle(text("../t3", "a bad id"))
        XCTAssertFalse(sent.ops.contains("desk.textState"))
        XCTAssertEqual(bridge.texts, [])
        await host.handle(text("t4", " \n "))
        XCTAssertEqual(sent.last?.text("reason"), "empty")
        await host.handle(text("t5", String(repeating: "x", count: 10_001)))
        XCTAssertEqual(sent.last?.text("reason"), "too_long")
        await host.handle(.event("desk.text", ["session": "session-1", "id": "t6", "text": 7]))
        XCTAssertEqual(sent.last?.text("reason"), "empty")
        XCTAssertEqual(bridge.texts, [])
        await host.handle(.event("desk.bye", ["session": "session-1"]))
        await host.handle(text("t7", "too late"))
        XCTAssertEqual(bridge.texts, [])
    }

    /// Could not be written (the disk is full): it has not arrived, and the supporter hears nothing else.
    func testATextThatCannotBeKeptHasNotArrived() async throws {
        let sent = Sent()
        let host = makeHost(sent)
        await accept(host)
        try FileManager.default.removeItem(at: folder)
        await host.handle(text("t1", "ABC"))
        XCTAssertFalse(sent.ops.contains("desk.textState"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await host.handle(text("t1", "ABC"))
        XCTAssertEqual(sent.last?.text("state"), "received")
        XCTAssertEqual(bridge.texts.count, 1)
    }

    // ---- the person sends one ----

    func testATextOfThePersonGoesOutAndItsAnswerIsKept() async throws {
        let sent = Sent()
        let host = makeHost(sent)
        await accept(host, takesText: true)
        XCTAssertEqual(host.status.takesText, true)
        host.say(SessionText(id: "p1", text: "error\r\n0x80070005", session: "", viewer: "Anna"))
        XCTAssertEqual(host.status.sent, SentText(id: "p1", state: .underWay))
        try await until("the text") { sent.last?.op == "desk.text" }
        XCTAssertEqual(sent.last, .event("desk.text", ["session": "session-1", "id": "p1", "text": "error\n0x80070005"]))
        await host.handle(.event("desk.textState", ["session": "session-1", "id": "other", "state": "received"]))
        await host.handle(.event("desk.textState", ["session": "session-2", "id": "p1", "state": "received"]))
        XCTAssertEqual(host.status.sent?.state, .underWay)
        await host.handle(.event("desk.textState", ["session": "session-1", "id": "p1", "state": "refused", "reason": "too_many"]))
        XCTAssertEqual(host.status.sent, SentText(id: "p1", state: .refused, reason: "too_many"))
        await host.handle(.event("desk.textState", ["session": "session-1", "id": "p1", "state": "received"]))
        XCTAssertEqual(host.status.sent, SentText(id: "p1", state: .received))
    }

    func testNothingGoesToAViewerThatDoesNotTakeItOrToSomebodyElse() async throws {
        let sent = Sent()
        let host = makeHost(sent)
        host.say(SessionText(id: "p0", text: "nobody there", session: "", viewer: "Anna"))
        XCTAssertEqual(host.status.sent, SentText(id: "p0", state: .refused, reason: "not_accepted"))
        await accept(host)
        XCTAssertNil(host.status.takesText, "a supporter's program from before step 17 C")
        host.say(SessionText(id: "p1", text: "not to an old one", session: "", viewer: "Anna"))
        XCTAssertEqual(host.status.sent?.state, .refused)
        await host.handle(.event("desk.bye", ["session": "session-1"]))
        await accept(host, "session-2", takesText: true, viewer: "Max")
        host.say(SessionText(id: "p2", text: "written for Anna", session: "", viewer: "Anna"))
        XCTAssertEqual(host.status.sent, SentText(id: "p2", state: .refused, reason: "not_accepted"))
        host.say(SessionText(id: "p3", text: String(repeating: "x", count: 10_001), session: "", viewer: "Max"))
        XCTAssertEqual(host.status.sent, SentText(id: "p3", state: .refused, reason: "too_long"))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(sent.ops.contains("desk.text"))
    }

    /// The session moves from the app to the broadcast extension: that host has not seen the viewer's hello, so the server says it again.
    func testTheViewerStillTakesTextsAfterTheMove() async {
        let sent = Sent()
        bridge.allowed = AllowedSession(session: "session-1", viewer: "Anna")
        let host = makeHost(sent)
        await host.adopt(.event("desk.handover", ["session": "session-1", "viewer": "Anna", "mode": "view", "text": true]))
        XCTAssertEqual(host.status.takesText, true)
        await host.handle(text("t1", "ABC"))
        XCTAssertEqual(bridge.texts.count, 1)
        await host.adopt(.event("desk.handover", ["session": "session-1", "viewer": "Anna", "mode": "view"]))
        XCTAssertNil(host.status.takesText)
    }

    /// What the viewer reads: only a host that says so gets texts, and it says no clipboard.
    func testTheSessionSaysThatItTakesTexts() {
        let features = ScreenStream(open: .event("screen.open", ["session": "session-1"])).features
        XCTAssertTrue(features.bool("text"))
        XCTAssertFalse(features.bool("clipboard", true))
    }

    // ---- tools ----

    private func text(_ id: String, _ text: String, session: String = "session-1") -> AgentFrame { .event("desk.text", ["session": session, "id": id, "text": text]) }

    private func accept(_ host: QuickDeskHost, _ session: String = "session-1", takesText: Bool = false, viewer: String = "Anna") async {
        var hello: [String: Any] = ["session": session, "viewer": viewer, "server": "Support", "inviteOwner": true, "mode": "view"]
        if takesText { hello["text"] = true }
        await host.handle(.event("desk.hello", hello))
        await host.handshake.settled()
        XCTAssertEqual(host.status.viewer, viewer)
    }

    private func configuration() -> HostConfig {
        HostConfig(target: QuickDeskTarget(server: URL(string: "https://desk.example.invalid")!), deviceName: "iPhone", device: "phone", version: "0", password: "Ab3xYz",
                   pcKey: nil, registration: nil, screen: PixelSize(width: 320, height: 640))
    }

    private func makeHost(_ sent: Sent) -> QuickDeskHost {
        let host = QuickDeskHost(config: configuration(), role: .broadcast, bridge: bridge) { _ in true }
        host.outlet = { sent.add($0) }
        return host
    }
}
