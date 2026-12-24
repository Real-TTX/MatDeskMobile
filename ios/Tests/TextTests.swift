import DeskHost
import UserNotifications
import XCTest
@testable import QuickDesk

/// Texts between the supporter and the person, as the page has them (Matgate step 17 C). The broadcast's host is the status the test writes; port 1 answers nobody.
@MainActor
final class TextTests: XCTestCase {
    private var folder: URL!
    private var bridge: Bridge!
    private var models: [AppModel] = []
    private var clipboard: [String] = []
    private var removed: [String] = []
    private var now = Date()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        bridge = Bridge(folder: folder)
        (clipboard, removed, now) = ([], [], Date())
    }

    override func tearDown() async throws {
        for model in models { model.stopAppHost() }
        models = []
        bridge = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeModel() -> AppModel {
        let system = Notifications(status: { .authorized }, ask: {}, post: { _, _ in }, remove: { [weak self] identifier in
            MainActor.assumeIsolated { self?.removed.append(identifier) }
        })
        let model = AppModel(bridge: bridge, notifications: system, clipboard: { [weak self] in self?.clipboard.append($0) }, clock: { [weak self] in self?.now ?? Date() })
        models.append(model)
        return model
    }

    /// The broadcast runs, and this supporter watches.
    private func watched(by viewer: String? = "Anna", takesText: Bool? = true, sent: SentText? = nil) {
        if bridge.config == nil {
            bridge.config = HostConfig(target: QuickDeskTarget(server: URL(string: "http://127.0.0.1:1")!), deviceName: "iPhone", device: "phone", version: "0.1.0",
                                       password: "Ab3xYz", pcKey: nil, registration: nil, screen: PixelSize(width: 1320, height: 2868))
        }
        bridge.status = HostStatus(phase: .online, deskId: "123456789", viewer: viewer, takesText: takesText, sent: sent)
    }

    private func comes(_ id: String, _ text: String, from viewer: String = "Anna", after seconds: Double = 0) {
        XCTAssertTrue(bridge.keep(SessionText(id: id, text: text, session: "session-1", viewer: viewer, at: Date() + seconds)))
    }

    /// Reads what the bridge has, as the timer and the extension's knock do.
    private func look(_ model: AppModel) { model.scene(active: true) }

    // ---- from the supporter ----

    func testATextIsShownAndCopiedOnlyWithATap() {
        watched()
        let model = makeModel()
        comes("t1", "first")
        comes("t2", "second", after: 1)
        look(model)
        XCTAssertEqual(model.texts.map(\.text), ["second", "first"])
        XCTAssertEqual(clipboard, [], "nothing gets there by itself")
        XCTAssertTrue(removed.contains("text"), "the notification has done its work")
        model.copy(model.texts[1])
        XCTAssertEqual(clipboard, ["first"])
        model.putAway(model.texts[1])
        XCTAssertEqual(model.texts.map(\.id), ["t2"])
        look(model)
        XCTAssertEqual(model.texts.map(\.id), ["t2"], "and it does not come back")
    }

    /// The help is over, and the person still needs the address.
    func testATextStaysWhenTheSessionIsOver() {
        watched()
        comes("t1", "https://example.com")
        let model = makeModel()
        watched(by: nil, takesText: nil)
        look(model)
        model.stopSharing()
        bridge.status = HostStatus(phase: .stopped)
        look(model)
        XCTAssertFalse(model.isSharing)
        XCTAssertEqual(model.texts.count, 1)
        // QuickDesk was ended and opened again
        XCTAssertEqual(makeModel().texts.count, 1)
        model.changeServer()
        XCTAssertEqual(model.texts, [], "nothing of the server before")
        XCTAssertEqual(bridge.texts, [])
    }

    /// Without a configuration there was no use of QuickDesk these texts belong to.
    func testTextsGoWithTheConfiguration() {
        comes("t1", "old")
        XCTAssertEqual(makeModel().texts, [])
        XCTAssertEqual(bridge.texts, [])
    }

    /// The page is in the picture: Max would read what Anna wrote.
    func testTheNextSupporterSeesNothingOfTheOneBefore() {
        for (next, stays) in [("Anna", true), ("Max", false)] {
            bridge.forgetTexts()
            watched()
            comes("t1", "for you, from Anna")
            let model = makeModel()
            let anna = DeskQuestion(session: "session-1", viewer: "Anna", server: "Support", invited: true, askedAt: Date())
            model.question = anna
            model.answer(true, to: anna)
            look(model)
            model.draft = "to Anna"
            let question = DeskQuestion(session: "session-2", viewer: next, server: "Support", invited: true, askedAt: Date())
            model.question = question
            model.answer(false, to: question)
            XCTAssertEqual(model.texts.count, 1, "they were not let in")
            XCTAssertEqual(model.draft, "to Anna")
            model.question = question
            model.answer(true, to: question)
            XCTAssertEqual(model.texts.count, stays ? 1 : 0, next)
            XCTAssertEqual(model.draft, stays ? "to Anna" : "", next)
        }
    }

    /// The server names nobody: then nobody knows whether it is the same one.
    func testASupporterWithoutANameIsAlwaysAnotherOne() {
        watched(by: "?")
        comes("t1", "from somebody", from: "?")
        let model = makeModel()
        for session in ["session-2", "session-3"] {
            model.draft = "to somebody"
            let question = DeskQuestion(session: session, viewer: "?", server: "Support", invited: true, askedAt: Date())
            model.question = question
            model.answer(true, to: question)
            XCTAssertEqual(model.texts, [])
            XCTAssertEqual(model.draft, "")
        }
    }

    func testALongTextIsShownInPart() {
        XCTAssertFalse(ReceivedText.isLong("https://example.com"))
        XCTAssertFalse(ReceivedText.isLong(String(repeating: "x\n", count: 9) + "x"))
        XCTAssertTrue(ReceivedText.isLong(String(repeating: "x\n", count: 10) + "x"))
        XCTAssertTrue(ReceivedText.isLong(String(repeating: "x", count: 601)))
    }

    // ---- to the supporter ----

    /// A supporter's program from before step 17 C, an older server, and nobody at all: no field that leads nowhere.
    func testTheFieldIsOnlyThereForSomebodyWhoTakesTexts() {
        watched(takesText: nil)
        let model = makeModel()
        XCTAssertFalse(model.takesText)
        model.draft = "x"
        XCTAssertFalse(model.canSend)
        model.sendText()
        XCTAssertNil(bridge.outgoing)
        watched()
        look(model)
        XCTAssertTrue(model.takesText)
        XCTAssertTrue(model.canSend)
        watched(by: nil, takesText: nil)
        look(model)
        XCTAssertFalse(model.takesText)
    }

    func testATextGoesToTheExtensionAndTheFieldIsEmptyOnceItHasArrived() async {
        watched()
        let model = makeModel()
        let broadcast = Bridge(folder: folder)
        let knocks = expectation(description: "the extension hears it")
        broadcast.observe(.sendText) { knocks.fulfill() }
        model.draft = " \n"
        XCTAssertFalse(model.canSend)
        model.draft = "error\r\n0x80070005"
        model.sendText()
        await fulfillment(of: [knocks], timeout: 5)
        let sent = broadcast.takeOutgoing()
        XCTAssertEqual(sent?.text, "error\n0x80070005")
        XCTAssertEqual(sent?.viewer, "Anna")
        XCTAssertFalse(model.canSend, "one after the other")
        XCTAssertEqual(model.sendLine?.isProblem, false)
        watched(sent: SentText(id: sent?.id ?? "", state: .underWay))
        look(model)
        XCTAssertEqual(model.sending?.state, .underWay)
        XCTAssertNotEqual(model.draft, "", "nothing has arrived yet")
        watched(sent: SentText(id: sent?.id ?? "", state: .received))
        look(model)
        XCTAssertEqual(model.sending?.state, .arrived)
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(model.sendLine?.isProblem, false)
        model.draft = "the next one"
        XCTAssertNil(model.sendLine)
        XCTAssertTrue(model.canSend)
    }

    func testWhatWasWrittenMeanwhileStays() {
        watched()
        let model = makeModel()
        model.draft = "one"
        model.sendText()
        model.draft = "one and two"
        watched(sent: SentText(id: model.sending?.text.id ?? "", state: .received))
        look(model)
        XCTAssertEqual(model.draft, "one and two")
    }

    /// The answer was lost: the second try has the id of the first, so that the supporter sees the text once.
    func testATextThatDidNotArriveIsTriedAgainUnderItsId() throws {
        watched()
        let model = makeModel()
        model.draft = "error"
        model.sendText()
        let first = try XCTUnwrap(bridge.takeOutgoing())
        now += SessionText.answerTime - 1
        look(model)
        XCTAssertEqual(model.sending?.state, .underWay)
        now += 2
        look(model)
        XCTAssertEqual(model.sending?.state, .failed(nil))
        XCTAssertEqual(model.sendLine?.isProblem, true)
        XCTAssertEqual(model.draft, "error")
        model.sendText()
        XCTAssertEqual(bridge.outgoing?.id, first.id)
        XCTAssertEqual(model.sending?.state, .underWay)
        // refused: the reason of the first try is still in the status while the extension has not read the second one
        _ = bridge.takeOutgoing()
        watched(sent: SentText(id: first.id, state: .refused, reason: "too_many"))
        look(model)
        XCTAssertEqual(model.sending?.state, .failed("too_many"))
        let tooMany = model.sendLine?.text
        model.sendText()
        look(model)
        XCTAssertEqual(model.sending?.state, .underWay)
        // it answers after all, later than expected
        _ = bridge.takeOutgoing()
        watched(sent: SentText(id: first.id, state: .underWay))
        now += SessionText.answerTime + 1
        look(model)
        XCTAssertEqual(model.sending?.state, .failed(nil))
        XCTAssertNotEqual(model.sendLine?.text, tooMany)
        watched(sent: SentText(id: first.id, state: .received))
        look(model)
        XCTAssertEqual(model.sending?.state, .arrived)
        XCTAssertEqual(model.draft, "")
        model.draft = "another"
        model.sendText()
        XCTAssertNotEqual(bridge.outgoing?.id, first.id)
    }

    func testATextThatIsTooLongIsSaidBeforeItIsSent() {
        watched()
        let model = makeModel()
        model.draft = String(repeating: "x", count: SessionText.maxLength + 1)
        XCTAssertFalse(model.canSend)
        XCTAssertEqual(model.sendLine?.isProblem, true)
        model.draft.removeLast()
        XCTAssertTrue(model.canSend)
        XCTAssertNil(model.sendLine)
    }

    func testWhatIsPastedIsAddedToWhatIsThere() {
        watched()
        let model = makeModel()
        model.paste("a\r\nb\u{202E}")
        XCTAssertEqual(model.draft, "a\nb")
        model.draft = "My address:"
        model.paste("10.0.0.1")
        XCTAssertEqual(model.draft, "My address:\n10.0.0.1")
        model.draft = "Key: "
        model.paste("4711")
        XCTAssertEqual(model.draft, "Key: 4711")
    }

    /// "End" and "Stop sharing": what was about to be sent does not go out any more.
    func testNothingIsSentAfterTheEnd() {
        watched()
        let model = makeModel()
        for end in [model.endSession, model.stopSharing] {
            model.draft = "x\(UUID())"
            now += SessionText.answerTime + 1
            look(model)
            model.sendText()
            XCTAssertNotNil(bridge.outgoing)
            end()
            XCTAssertNil(bridge.outgoing)
        }
    }
}

@MainActor
final class SystemPasteTests: XCTestCase {
    /// What the system hands over on a tap goes to the field: texts in their order, a link as its address.
    func testWhatWasCopiedArrives() async {
        let view = SystemPasteView()
        let came = expectation(description: "pasted")
        var pasted = ""
        view.onPaste = { pasted = $0; came.fulfill() }
        view.paste(itemProviders: [NSItemProvider(object: "4711" as NSString), NSItemProvider(object: URL(string: "https://example.com/hilfe")! as NSURL)])
        await fulfillment(of: [came], timeout: 5)
        XCTAssertEqual(pasted, "4711\nhttps://example.com/hilfe")
        XCTAssertGreaterThanOrEqual(view.size.height, 44)
    }
}
