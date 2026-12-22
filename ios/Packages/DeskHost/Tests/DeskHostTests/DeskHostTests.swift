import CoreVideo
import XCTest
@testable import DeskHost

final class WireTests: XCTestCase {
    func testAFrameGoesThereAndBackAsMatgateWritesIt() throws {
        let frame = AgentFrame(id: 7, kind: "res", op: "screen.open", data: ["session": "abcdefgh", "width": 1179, "input": "blocked"], payload: Data([1, 2, 3]))
        let message = AgentWire.encode(frame)
        let length = Int(message[0]) << 24 | Int(message[1]) << 16 | Int(message[2]) << 8 | Int(message[3])
        XCTAssertEqual(message.count, 4 + length + 3)
        let header = try XCTUnwrap(try JSONSerialization.jsonObject(with: message.subdata(in: 4..<(4 + length))) as? [String: Any])
        XCTAssertEqual(header["kind"] as? String, "res")
        XCTAssertNil(header["error"], "nulls are left out as System.Text.Json writes them")
        let back = try AgentWire.decode(message)
        XCTAssertEqual(back, frame)
        XCTAssertEqual(back.int("width"), 1179)
        XCTAssertEqual(back.text("input"), "blocked")
    }

    func testAFieldOfTheWrongTypeReadsAsAbsent() throws {
        let frame = AgentFrame(kind: "evt", op: "desk.hello", data: ["inviteOwner": 1, "viewer": 5, "seq": true])
        let back = try AgentWire.decode(AgentWire.encode(frame))
        XCTAssertFalse(back.bool("inviteOwner"))
        XCTAssertNil(back.text("viewer"))
        XCTAssertEqual(back.int("seq", -1), -1)
    }

    func testABrokenMessageIsRefused() {
        XCTAssertThrowsError(try AgentWire.decode(Data([0, 0])))
        XCTAssertThrowsError(try AgentWire.decode(Data([0, 0, 0, 50, 123, 125])))
        XCTAssertThrowsError(try AgentWire.decode(Data([0, 0, 0, 2]) + Data("[]".utf8)))
    }
}

final class TargetTests: XCTestCase {
    // the example of docs/thixdesk-plan.md, "QuickDesk mit Adresse im Dateinamen"
    let planCode = "eyJ2IjoxLCJ1IjoiaHR0cHM6Ly9kZXNrLnJsdHguZGUiLCJpIjoiSzdRMiJ9"

    func testTheCodeOfTheFileNameIsReadFromALinkAFileNameOrAlone() throws {
        let expected = QuickDeskTarget(server: URL(string: "https://desk.rltx.de")!, invite: "K7Q2")
        XCTAssertEqual(QuickDeskTarget.parse("quickdesk://open/\(planCode)"), expected)
        XCTAssertEqual(QuickDeskTarget.parse("quickdesk://open?c=\(planCode)"), expected)
        XCTAssertEqual(QuickDeskTarget.parse("QuickDesk_\(planCode).exe"), expected)
        XCTAssertEqual(QuickDeskTarget.parse(planCode), expected)
        XCTAssertEqual(QuickDeskTarget.parse(" quickdesk://open/\(planCode)\n"), expected, "pasted")
        XCTAssertNil(QuickDeskTarget.parse("support.firma.de"), "an address is no link")
        XCTAssertEqual(expected.encode(), planCode, "the same bytes as Matgate's QuickDeskFiles.Code")
        XCTAssertEqual(expected.appLink?.absoluteString, "quickdesk://open/\(planCode)")
    }

    func testAPermanentLinkWinsAndBadCodesAreNoTarget() throws {
        let linked = QuickDeskTarget(server: URL(string: "https://desk.example.com/")!, invite: "K7Q2", name: "Support\u{202E} Muster", link: "k7q2m8px4r")
        let code = try XCTUnwrap(linked.encode())
        let back = try XCTUnwrap(QuickDeskTarget.parse(code))
        XCTAssertEqual(back.link, "K7Q2M8PX4R")
        XCTAssertNil(back.invite)
        XCTAssertEqual(back.code, "K7Q2M8PX4R")
        XCTAssertEqual(back.name, "Support Muster")
        XCTAssertEqual(back.server.absoluteString, "https://desk.example.com")
        XCTAssertNil(QuickDeskTarget.parse(Base64URL.encode(Data(#"{"v":1,"u":"http://desk.example.com"}"#.utf8))), "plain http only on this device")
        XCTAssertNil(QuickDeskTarget.parse(Base64URL.encode(Data(#"{"v":2,"u":"https://desk.example.com"}"#.utf8))))
        XCTAssertNil(QuickDeskTarget.parse("quickdesk://open/!!"))
    }

    func testATypedAddressIsHttps() {
        XCTAssertEqual(QuickDeskTarget.server(typed: " support.firma.de ")?.absoluteString, "https://support.firma.de")
        XCTAssertEqual(QuickDeskTarget.server(typed: "https://Desk.Example.com/")?.absoluteString, "https://desk.example.com")
        XCTAssertEqual(QuickDeskTarget.server(typed: "http://desk.example.com/support")?.absoluteString, "https://desk.example.com/support", "never without encryption")
        XCTAssertEqual(QuickDeskTarget.server(typed: "http://127.0.0.1:5080")?.absoluteString, "http://127.0.0.1:5080", "this device itself: the tests")
        XCTAssertNil(QuickDeskTarget.server(typed: "kein server"))
        XCTAssertNil(QuickDeskTarget.server(typed: "ftp://desk.example.com"))
    }

    /// What a support really sends: the page of its permanent link, or the download for the PC. Taken for the address of a server, QuickDesk tried to connect for ever.
    func testALinkForTheBrowserIsTheSameLink() {
        let server = URL(string: "https://desk.matcloud.info")!
        XCTAssertEqual(QuickDeskTarget.web("https://desk.matcloud.info/q/K7Q2M8PX4R"), QuickDeskTarget(server: server, link: "K7Q2M8PX4R"))
        XCTAssertEqual(QuickDeskTarget.web(" https://Desk.MatCloud.info/q/k7q2m8px4r/?lang=de\n"), QuickDeskTarget(server: server, link: "K7Q2M8PX4R"))
        XCTAssertEqual(QuickDeskTarget.web("desk.matcloud.info/q/K7Q2M8PX4R"), QuickDeskTarget(server: server, link: "K7Q2M8PX4R"), "a browser shows it without https://")
        XCTAssertEqual(QuickDeskTarget.web("https://desk.matcloud.info/desk/quick/K7Q2/windows"), QuickDeskTarget(server: server, invite: "K7Q2"))
        XCTAssertEqual(QuickDeskTarget.web("https://desk.matcloud.info/desk/quick/K7Q2M8PX4R/macos-x64"), QuickDeskTarget(server: server, link: "K7Q2M8PX4R"))
        let below = URL(string: "https://firma.example.com/support/desk")!
        XCTAssertEqual(QuickDeskTarget.web("https://firma.example.com/support/desk/q/K7Q2M8PX4R"), QuickDeskTarget(server: below, link: "K7Q2M8PX4R"))
        XCTAssertEqual(QuickDeskTarget.web("https://firma.example.com/support/desk/desk/quick/K7Q2/macos"), QuickDeskTarget(server: below, invite: "K7Q2"))
        for other in ["https://desk.matcloud.info", "https://desk.matcloud.info/q", "https://desk.matcloud.info/q/K7Q2", "https://desk.matcloud.info/desk/quick/K7Q2",
                      "https://desk.matcloud.info/desk/quick/brand/muster_1/3.png", "quickdesk://open/\(planCode)", "ftp://desk.matcloud.info/q/K7Q2M8PX4R"] {
            XCTAssertNil(QuickDeskTarget.web(other), other)
        }
    }

    /// Many chats only copy a message as a whole: with the link in the middle of it the person read "neither a link nor an address".
    func testALinkIsFoundInTheMessageItCameWith() {
        let own = QuickDeskTarget(server: URL(string: "https://desk.rltx.de")!, invite: "K7Q2")
        let linked = QuickDeskTarget(server: URL(string: "https://desk.matcloud.info")!, link: "K7Q2M8PX4R")
        let messages = [
            "Hallo, hier der Link: quickdesk://open/\(planCode).": own,
            "Bitte öffnen:\nQuickDesk://open/\(planCode)\n\nViele Grüße\nAnna": own,
            "(quickdesk://open?c=\(planCode))": own,
            "Link:quickdesk://open/\(planCode)": own,
            "Laden Sie „QuickDesk_\(planCode).exe“, danke": own,
            "Support: <https://desk.matcloud.info/q/K7Q2M8PX4R>, bis gleich!": linked,
            "Rufen Sie desk.matcloud.info/q/K7Q2M8PX4R auf.": linked,
            "[Fernhilfe](https://desk.matcloud.info/q/K7Q2M8PX4R?lang=de)": linked,
            "quickdesk://open/abc oder https://desk.matcloud.info/q/K7Q2M8PX4R": linked,
        ]
        for (message, target) in messages { XCTAssertEqual(QuickDeskTarget.pasted(message), target, message) }
        for other in ["kein server", "support.firma.de", "Die Adresse ist https://support.firma.de.", "QuickDesk: bitte öffnen", "„…“", ""] {
            XCTAssertNil(QuickDeskTarget.pasted(other), other)
            XCTAssertFalse(QuickDeskTarget.isCut(other), other)
        }
    }

    /// Not all of it was copied, or a mail program broke it: asked as an address, "nobody answers there" sent the person looking in the wrong place.
    func testALinkThatWasCutIsNoAddress() {
        for cut in ["quickdesk://open/abc", "quickdesk://open/", "Hier: quickdesk://open/\(planCode.prefix(40)).",
                    "https://desk.matcloud.info/q/K7Q2M8", "desk.matcloud.info/q/K7Q2M8.", "https://firma.example.com/support/desk/quick/K7Q2"] {
            XCTAssertNil(QuickDeskTarget.pasted(cut), cut)
            XCTAssertTrue(QuickDeskTarget.isCut(cut), cut)
        }
        for address in ["https://support.firma.de", "firma.example.com/support/desk", "https://desk.matcloud.info/q"] {
            XCTAssertFalse(QuickDeskTarget.isCut(address), address)
        }
    }

    func testThePcKeyIsMatgates() {
        // computed with .NET's HMACSHA256 over the same input (PcKey.Compute)
        XCTAssertEqual(PcKey.compute(machineId: "0f2c6a1e-5b7d-4c11-9e3a-6b8d2f4a9c01", server: URL(string: "https://Desk.MatCloud.info/")!),
                       "DimgrHDyqTdCpTJkVuHEVRYq5GfSysQOtC7DYAbE0ls")
        XCTAssertEqual(PcKey.origin(URL(string: "https://desk.example.com:443/x")!), "https://desk.example.com")
        XCTAssertEqual(PcKey.origin(URL(string: "http://localhost:5080")!), "http://localhost:5080")
        XCTAssertNil(PcKey.compute(machineId: "0000-0000", server: QuickDeskTarget.masterURL))
    }

    func testADesignIsHeldToItsRules() throws {
        let json = ##"{"designId":"muster_1","version":3,"name":" Muster\u0007 IT ","accent":{"light":"#9333ea","dark":"red"},"contact":{"phone":"+49 (30) 123","email":"a@b","web":"http://x.de"},"logo":"/desk/quick/brand/muster_1/3.png","questionNote":"Wir rufen vorher an."}"##
        let brand = try XCTUnwrap(try JSONDecoder().decode(DeskBrand.self, from: Data(json.utf8)).cleaned())
        XCTAssertEqual(brand.name, "Muster IT")
        XCTAssertEqual(brand.accent?.light, "#9333EA")
        XCTAssertNil(brand.accent?.dark)
        XCTAssertEqual(brand.contact?.phone, "+49 (30) 123")
        XCTAssertNil(brand.contact?.email)
        XCTAssertNil(brand.contact?.web)
        XCTAssertEqual(brand.logo, "/desk/quick/brand/muster_1/3.png")
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]) + Data("IHDR".utf8) + Data([0, 0, 0, 64, 0, 0, 0, 64])
        png += Data(count: 20)
        XCTAssertTrue(DeskServerAPI.isAcceptableLogo(png))
        png[19] = 255; png[18] = 1
        XCTAssertFalse(DeskServerAPI.isAcceptableLogo(png), "wider than 256")
    }
}

final class HandshakeTests: XCTestCase {
    final class Sent: @unchecked Sendable {
        var frames: [AgentFrame] = []
        let lock = NSLock()
        func add(_ frame: AgentFrame) { lock.withLock { frames.append(frame) } }
        var ops: [String] { lock.withLock { frames.map(\.op) } }
        var last: AgentFrame? { lock.withLock { frames.last } }
    }

    func hello(_ session: String = "session-1", invite: Bool = false, anonymous: Bool = false) -> AgentFrame {
        var data: [String: Any] = ["session": session, "viewer": "Max Muster", "server": "Support", "inviteOwner": invite, "mode": "view"]
        if anonymous { data["anonymous"] = true }
        return .event("desk.hello", data)
    }

    func testThePasswordThenTheQuestionThenViewOnly() async {
        let sent = Sent()
        let asked = Sent()
        let handshake = DeskHandshake(password: "Ab3xYz", send: { sent.add($0) }, confirm: { question in
            asked.add(.event("asked", ["viewer": question.viewer]))
            return true
        })
        await handshake.handle(hello())
        XCTAssertEqual(sent.last?.op, "desk.auth")
        XCTAssertEqual(sent.last?.int("attemptsLeft"), 3)
        await handshake.handle(.event("desk.password", ["session": "session-1", "password": "Ab3xYz"]))
        await handshake.settled()
        XCTAssertEqual(asked.last?.text("viewer"), "Max Muster")
        XCTAssertEqual(sent.last?.op, "desk.accepted")
        XCTAssertEqual(sent.last?.text("mode"), "view", "a phone is only ever watched")
        XCTAssertEqual(handshake.acceptedSession, "session-1")

        await handshake.handle(.event("desk.requestControl", ["session": "session-1"]))
        XCTAssertEqual(sent.last?.op, "desk.mode")
        XCTAssertEqual(sent.last?.text("reason"), "unsupported")

        // a second viewer meanwhile: busy
        await handshake.handle(hello("session-2"))
        XCTAssertEqual(sent.last?.text("reason"), "busy")

        await handshake.handle(.event("desk.bye", ["session": "session-1"]))
        XCTAssertNil(handshake.acceptedSession)
    }

    func testThreeWrongPasswordsCloseTheDoorForThirtySeconds() async {
        let sent = Sent()
        let now = TestClock(Date(timeIntervalSince1970: 1000))
        let handshake = DeskHandshake(password: "Ab3xYz", send: { sent.add($0) }, confirm: { _ in XCTFail("never asked"); return false }, clock: { now.value })
        await handshake.handle(hello())
        for left in [2, 1] {
            await handshake.handle(.event("desk.password", ["session": "session-1", "password": "wrong"]))
            XCTAssertEqual(sent.last?.int("attemptsLeft"), left)
        }
        await handshake.handle(.event("desk.password", ["session": "session-1", "password": "wrong"]))
        XCTAssertEqual(sent.last?.op, "desk.denied")
        XCTAssertEqual(sent.last?.text("reason"), "password")
        await handshake.handle(hello("session-3"))
        XCTAssertEqual(sent.last?.text("reason"), "password")
        now.value += 31
        await handshake.handle(hello("session-4"))
        XCTAssertEqual(sent.last?.op, "desk.auth")
    }

    /// The door is closed for half a minute - not for the hour the clock is set back meanwhile.
    func testTheDoorOpensAgainWhenTheClockIsSetBack() async {
        let sent = HandshakeTests.Sent()
        let now = TestClock(Date(timeIntervalSince1970: 100_000))
        let handshake = DeskHandshake(password: "Ab3xYz", send: { sent.add($0) }, confirm: { _ in XCTFail("never asked"); return false }, clock: { now.value })
        await handshake.handle(hello())
        for _ in 0..<DeskHandshake.tries { await handshake.handle(.event("desk.password", ["session": "session-1", "password": "wrong"])) }
        await handshake.handle(hello("session-2"))
        XCTAssertEqual(sent.last?.op, "desk.denied")
        now.value -= 3600
        await handshake.handle(hello("session-3"))
        XCTAssertEqual(sent.last?.op, "desk.auth")
    }

    func testTheSupportersOwnInvitationSkipsThePasswordNeverTheQuestionAndNoIsNo() async {
        let sent = Sent()
        let handshake = DeskHandshake(password: "Ab3xYz", send: { sent.add($0) }, confirm: { _ in false })
        await handshake.handle(hello(invite: true))
        await handshake.settled()
        XCTAssertEqual(sent.ops, ["desk.denied"])
        XCTAssertEqual(sent.last?.text("reason"), "declined")
        XCTAssertNil(handshake.state.session)
    }

    /// Nobody was at the device: the supporter read "declined", took it for a no and did not try again.
    func testTheServerGivesUpFirst() {
        XCTAssertGreaterThan(DeskHandshake.answerTime, 180 + 10, "its three minutes end first (DeskRelay.AnswerTimeout): only it can say that nobody answered")
    }

    func testAnAnonymousViewerIsRefusedWithoutAsking() async {
        let sent = Sent()
        let handshake = DeskHandshake(send: { sent.add($0) }, confirm: { _ in XCTFail("never asked"); return true })
        await handshake.handle(hello(invite: true, anonymous: true))
        XCTAssertEqual(sent.last?.text("reason"), "declined")
    }

    func testAPasswordIsSixCharactersOfTheAlphabet() {
        for _ in 0..<50 {
            let password = DeskHandshake.newPassword()
            XCTAssertEqual(password.count, 6)
            XCTAssertTrue(password.allSatisfy { DeskHandshake.passwordAlphabet.contains($0) })
        }
        XCTAssertTrue(DeskHandshake.same("abc", "abc"))
        XCTAssertFalse(DeskHandshake.same("abc", "abd"))
        XCTAssertFalse(DeskHandshake.same("abc", "abcd"))
    }
}

final class ScreenStreamTests: XCTestCase {
    func open(_ data: [String: Any] = [:]) -> AgentFrame {
        AgentFrame(id: 3, kind: "req", op: "screen.open", data: ["session": "session-1", "picture": "h264", "maxWidth": 2560, "quality": "auto"].merging(data) { $1 })
    }

    func testAPortraitPhoneIsShownUprightEvenAndWithinTheLevel() {
        let stream = ScreenStream(open: open())
        let iPhone = PixelSize(width: 1179, height: 2556)
        let video = stream.videoSize(for: iPhone)
        XCTAssertEqual(video.height % 2, 0)
        XCTAssertEqual(video.width % 2, 0)
        XCTAssertLessThanOrEqual(max(video.width, video.height), ScreenStream.longestVideoSide)
        XCTAssertGreaterThan(video.height, video.width, "portrait stays portrait")
        let ready = stream.ready(screen: iPhone, name: "Annas iPhone")
        XCTAssertEqual(ready["width"] as? Int, 1179)
        // what the viewer's page would make of them (AgentScreenPage.cs): a note over the picture, a button for the microphone and a setting nobody finds
        XCTAssertEqual(ready["input"] as? String, "ok", "not \"blocked\", that is a Mac that swallows mouse and keys")
        XCTAssertNil(ready["microphone"])
        XCTAssertNil(ready["gamepad"])
        let monitor = stream.announce(screen: iPhone, video: video, name: "Annas iPhone")
        XCTAssertEqual(monitor?.text("picture"), "h264")
        XCTAssertEqual(monitor?.int("videoHeight"), video.height)
        XCTAssertNil(stream.announce(screen: iPhone, video: video, name: "Annas iPhone"), "only when something changed")
        // turned: announced again
        XCTAssertNotNil(stream.announce(screen: PixelSize(width: 2556, height: 1179), video: stream.videoSize(for: PixelSize(width: 2556, height: 1179)), name: "x"))
    }

    func testAtMostThreePicturesWaitForAnAnswerThenAKeyPictureAfterThreeSeconds() {
        let now = TestClock(Date(timeIntervalSince1970: 0))
        let stream = ScreenStream(open: open(), clock: { now.value })
        var first = true
        for _ in 0..<3 {
            now.value += 0.1
            let (take, key) = stream.mayTake()
            XCTAssertTrue(take)
            XCTAssertEqual(key, first)
            let frame = stream.video(Data([0, 0, 0, 1, 0x65]), key: key, size: PixelSize(width: 2, height: 2))
            XCTAssertEqual(frame.int("seq") > 0, true)
            first = false
        }
        now.value += 0.1
        XCTAssertFalse(stream.mayTake().take)
        stream.handle(.event("screen.ack", ["session": "session-1", "seq": 2]))
        now.value += 0.1
        for _ in 0..<2 {
            XCTAssertTrue(stream.mayTake().take)
            _ = stream.video(Data(), key: false, size: PixelSize(width: 2, height: 2))
            now.value += 0.1
        }
        XCTAssertFalse(stream.mayTake().take, "seq 3, 4 and 5 wait")
        now.value += 3.1
        let (take, key) = stream.mayTake()
        XCTAssertTrue(take)
        XCTAssertTrue(key, "nobody answered for three seconds: start again with a key picture")
        stream.handle(.event("screen.key", ["session": "session-1"]))
        XCTAssertTrue(stream.handle(.event("screen.config", ["session": "session-1", "picture": "tiles"])))
        XCTAssertEqual(stream.picture, "tiles")
        XCTAssertFalse(stream.closed)
        stream.close()
        XCTAssertTrue(stream.closed)
        XCTAssertFalse(stream.mayTake().take)
        XCTAssertEqual(ScreenStream.ended(session: "session-1").text("reason"), "closed")
    }

    /// The person read for ten seconds (ReplayKit is silent then) and swipes: three pictures go out at once, and the first answer takes longer than the next picture. The
    /// viewer's three seconds begin now, not with its last answer - else every swipe on a slow line began with a needless key picture and up to six open ones.
    func testTheTimeToAnswerBeginsWithTheFirstOpenPicture() {
        for picture in ["h264", "tiles"] {
            let now = TestClock(Date(timeIntervalSince1970: 0))
            let stream = ScreenStream(open: open(["picture": picture]), clock: { now.value })
            let size = PixelSize(width: 2, height: 2)
            func show() -> Bool {
                let (take, key) = stream.mayTake()
                guard take else { return false }
                if picture == "tiles" { _ = stream.tiles([(0, 0, 2, 2, Data([1]))], key: key, size: size) } else { _ = stream.video(Data([1]), key: key, size: size) }
                return true
            }
            let step = 1 / stream.framesPerSecond
            XCTAssertTrue(show())
            stream.handle(.event("screen.ack", ["session": "session-1", "seq": 1]))
            now.value += 10
            for _ in 0..<3 {
                XCTAssertTrue(show(), picture)
                now.value += step
            }
            XCTAssertFalse(show(), "\(picture): three are open, the viewer has just got them")
            now.value += ScreenStream.ackPatience - 4 * step
            XCTAssertFalse(show(), picture)
            now.value += 2 * step
            let (take, key) = stream.mayTake()
            XCTAssertTrue(take, "\(picture): three seconds without an answer")
            XCTAssertTrue(key)
        }
    }

    /// The supporter has the person correct a clock that was an hour fast, while he watches: the picture stood still until it had caught up.
    func testThePictureGoesOnWhenTheClockIsSetBack() {
        let size = PixelSize(width: 2, height: 2), now = TestClock(Date(timeIntervalSince1970: 100_000))
        let stream = ScreenStream(open: open(), clock: { now.value })
        XCTAssertTrue(stream.mayTake().take)
        _ = stream.video(Data([1]), key: true, size: size)
        stream.handle(.event("screen.ack", ["session": "session-1", "seq": 1]))
        now.value -= 3600
        XCTAssertTrue(stream.mayTake().take)
        _ = stream.video(Data([1]), key: false, size: size)
        XCTAssertFalse(stream.mayTake().take, "no more pictures a second than before")
        // three wait for an answer when it happens again
        for _ in 0..<2 {
            now.value += 0.1
            XCTAssertTrue(stream.mayTake().take)
            _ = stream.video(Data([1]), key: false, size: size)
        }
        now.value += 0.1
        XCTAssertFalse(stream.mayTake().take)
        now.value -= 3600
        let (take, key) = stream.mayTake()
        XCTAssertTrue(take)
        XCTAssertTrue(key, "nobody knows how long the three have waited: start again with a key picture")
    }

    /// The supporter sees a picture that stands still: after a second of failures he hears why, once, and again when it goes on.
    func testTheViewerHearsOfALastingFailureOnce() throws {
        let stream = ScreenStream(open: open())
        XCTAssertTrue(stream.works().isEmpty)
        for _ in 1..<ScreenStream.failuresUntilWord { XCTAssertTrue(stream.failed().isEmpty) }
        XCTAssertTrue(stream.works().isEmpty, "a short one is nobody's business")
        for _ in 1..<ScreenStream.failuresUntilWord { XCTAssertTrue(stream.failed().isEmpty) }
        let word = try XCTUnwrap(stream.failed().first)
        XCTAssertEqual(word.op, "screen.status")
        XCTAssertEqual(word.text("session"), "session-1")
        XCTAssertEqual(word.text("state"), "error")
        XCTAssertEqual(word.text("message"), "The screen could not be captured.", "the words of Mat.Agent")
        for _ in 0..<10 { XCTAssertTrue(stream.failed().isEmpty) }
        XCTAssertTrue(stream.owesKey)
        XCTAssertEqual(stream.works().first?.text("state"), "ok")
        XCTAssertTrue(stream.works().isEmpty)
    }

    func testAvccBecomesAnnexBWithTheParameterSetsInFront() {
        let avcc = Data([0, 0, 0, 2, 0x65, 0xAA, 0, 0, 0, 1, 0x06])
        let annexB = AnnexB.from(avcc: avcc, parameterSets: [Data([0x67, 0x42]), Data([0x68, 0xCE])])
        XCTAssertEqual(AnnexB.unitTypes(annexB), [7, 8, 5, 6])
    }

    func testATileIsZlibAsMatgateUnpacksIt() throws {
        var pixels = [UInt8](repeating: 0, count: 8 * 4 * 4)
        for index in pixels.indices { pixels[index] = UInt8(index % 251) }
        let packed = pixels.withUnsafeBytes { ScreenTiles.pack($0, stride: 8 * 4, x: 2, y: 1, width: 4, height: 2) }
        XCTAssertEqual(packed[0], 0x78)
        XCTAssertEqual((Int(packed[0]) << 8 | Int(packed[1])) % 31, 0, "a valid zlib header")
        let rows = try XCTUnwrap(ScreenTiles.unpack(packed, width: 4, height: 2))
        XCTAssertEqual([UInt8](rows.prefix(16)), Array(pixels[(1 * 32 + 8)..<(1 * 32 + 24)]))
        XCTAssertEqual(ScreenTiles.adler32(Data("Wikipedia".utf8)), 0x11E6_0398)
    }

    func testTheEncoderMakesAKeyPictureWithParameterSets() throws {
        let size = PixelSize(width: 320, height: 640)
        let encoder = try XCTUnwrap(H264Encoder(size: size, bitrate: 500_000, framesPerSecond: 30))
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary, &buffer)
        let picture = try XCTUnwrap(buffer)
        let done = expectation(description: "encoded")
        var result = EncodedPicture.dropped
        encoder.encode(picture, key: true) { made in
            result = made
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        guard case .picture(let data, let key) = result else { XCTFail("\(result)"); return }
        XCTAssertTrue(key)
        let types = AnnexB.unitTypes(data)
        XCTAssertEqual(Array(types.prefix(2)), [7, 8])
        XCTAssertTrue(types.contains(5))
        // Constrained Baseline: profile_idc 66 (the byte after the SPS header)
        let bytes = [UInt8](data)
        XCTAssertEqual(bytes[5], 66)
    }

    func testTheBridgeKeepsWhatTheAppAndTheExtensionSay() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bridge = Bridge(folder: folder)
        let target = QuickDeskTarget(server: QuickDeskTarget.masterURL, invite: "K7Q2")
        bridge.config = HostConfig(target: target, deviceName: "iPhone", device: "phone", version: "0.1.0", password: "Ab3xYz", pcKey: nil,
                                   registration: QuickRegistration(deskId: "123456789", attachToken: "mdq_x", expiresIfIdle: 120), screen: PixelSize(width: 1179, height: 2556))
        XCTAssertEqual(bridge.config?.registration?.deskId, "123456789")
        bridge.status = HostStatus(phase: .online, deskId: "123456789")
        XCTAssertTrue(bridge.status?.isAlive == true)
        bridge.status = HostStatus(phase: .online, heartbeat: Date(timeIntervalSinceNow: -60))
        XCTAssertFalse(bridge.status?.isAlive == true, "an extension that stopped without a word is not alive")
        bridge.answer = HostAnswer(session: "session-1", allow: false)
        XCTAssertEqual(bridge.answer, HostAnswer(session: "session-1", allow: false))
        try? FileManager.default.removeItem(at: folder)
    }

    func testAnApprovalInTheAppCoversTheSameViewerForFiveMinutes() {
        let now = Date()
        let approval = HostApproval(viewer: "Anna (Support)", until: now.addingTimeInterval(HostApproval.lasts))
        let asked = DeskQuestion(session: "s2", viewer: "Anna (Support)", server: "desk", invited: false, askedAt: now)
        XCTAssertTrue(approval.approves(asked, now: now.addingTimeInterval(60)))
        XCTAssertFalse(approval.approves(asked, now: now.addingTimeInterval(HostApproval.lasts + 1)), "five minutes, then the question again")
        var other = asked
        other.viewer = "Somebody else"
        XCTAssertFalse(approval.approves(other, now: now), "only the viewer the person allowed")
    }

    func testASessionHandedOverIsAcceptedWithoutAskingAgain() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bridge = Bridge(folder: folder)
        bridge.allowed = AllowedSession(session: "handover-session-1", viewer: "Anna Meier")
        let asked = Seen()
        let handshake = DeskHandshake(password: "Ab3xYz", bridge: bridge, send: { _ in }, confirm: { _ in asked.online = true; return false })
        XCTAssertTrue(handshake.adopt(session: "handover-session-1"))
        XCTAssertEqual(handshake.acceptedSession, "handover-session-1")
        XCTAssertEqual(handshake.state.viewer, "Anna Meier")
        XCTAssertFalse(asked.online, "the person answered on the app's host already")
        XCTAssertFalse(handshake.adopt(session: "bad id!"))
        XCTAssertEqual(handshake.acceptedSession, "handover-session-1", "no session from a malformed id")
        XCTAssertTrue(QuickDeskHost.deskFeatures.contains("handover"))
    }

    func testTheAppsHostStopsOnceTheBroadcastsHostIsThere() async {
        let config = HostConfig(target: QuickDeskTarget(server: URL(string: "https://desk.example.invalid")!), deviceName: "iPhone", device: "phone", version: "0",
                                password: "Ab3xYz", pcKey: nil, registration: nil, screen: PixelSize(width: 1, height: 1))
        let host = QuickDeskHost(config: config, role: .app) { _ in false }
        host.mayConnect = { false }
        await host.run()
        XCTAssertEqual(host.status.phase, .stopped, "no registration, no socket while the extension holds the connection")
        XCTAssertNil(host.status.deskId)
    }
}

final class TestClock: @unchecked Sendable {
    var value: Date
    init(_ value: Date) { self.value = value }
}
