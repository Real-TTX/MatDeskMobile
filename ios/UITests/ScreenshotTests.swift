import MatTestSupport
import XCTest

/// Shows QuickDesk in every state a person can meet and keeps a picture of each in `SCREENSHOT_DIR`. The states are made up (`QUICKDESK_DEMO`, AppModel.demo): nothing connects,
/// nothing is shared, and iOS asks nothing.
final class ScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    /// The pages: the name of the picture, the state, the texts that have to be there, and one that must not.
    private let pages: [(name: String, state: String, there: [String], notThere: String?)] = [
        ("01-address", "address", ["oder fügen Sie ihn unten ein", "MatDesk-Server verwenden"], "Abbrechen"),
        ("02-address-back", "return", ["Abbrechen"], nil),
        ("03-broken-link", "broken", ["Dieser Link ist unvollständig"], nil),
        ("04-connecting", "connecting", ["Verbinde mit dem Server"], "Bildschirm freigeben"),
        ("05-unreachable", "unreachable", ["ist nicht erreichbar", "prüfen Sie Ihre Internetverbindung"], "Bildschirm freigeben"),
        ("06-busy", "busy", ["gerade beschäftigt"], "Bildschirm freigeben"),
        ("07-no-server", "nowhere", ["antwortet kein Server für QuickDesk", "um einen neuen Link"], "Bildschirm freigeben"),
        ("08-blocked", "blocked", ["hat diesen Zugang gesperrt"], "Bildschirm freigeben"),
        ("09-own-network", "own-network", ["Prüfen Sie Ihr WLAN und ob QuickDesk das lokale Netzwerk benutzen darf"], "Bildschirm freigeben"),
        ("10-ready", "ready", ["Bereit. Nennen Sie Ihrem Support ID und Kennwort", "Tippen Sie darauf, um sie zu beenden"], nil),
        ("11-invited", "invited", ["Bereit. Ihr Support meldet sich bei Ihnen"], nil),
        ("12-lost", "lost", ["ist nicht erreichbar", "QuickDesk muss geöffnet bleiben"], nil),
        ("13-not-secure", "not-secure", ["nicht sicher verbinden"], "Bildschirm freigeben"),
        ("20-question", "question", ["Darf jemand Ihren Bildschirm ansehen?"], nil),
        ("21-allowed", "allowed", ["Doch nicht freigeben"], "Andere Adresse"),
        ("22-sharing", "sharing", ["Die Freigabe läuft", "Gerade sieht niemand Ihren Bildschirm", "Freigabe beenden"], "Andere Adresse"),
        ("22-sharing-expected", "expected", ["Die Verbindung ist abgebrochen", "Anna Berger sieht ihn, sobald die Verbindung steht", "Freigabe beenden"], "Andere Adresse"),
        ("23-watched", "watched", ["Anna Berger sieht Ihren Bildschirm", "Öffnen Sie jetzt die App, um die es geht", "Freigabe beenden"], "Andere Adresse"),
        ("24-notifications-off", "silent", ["Mitteilungen sind aus"], nil),
        ("25-refused-while-sharing", "refused", ["Freigabe beenden"], "Andere Adresse"),
        ("26-allowed-lost", "allowed-lost", ["Die Verbindung ist abgebrochen"], "Andere Adresse"),
        ("27-supporter-left", "supporter-left", ["Anna Berger ist nicht mehr verbunden", "Die Freigabe läuft"], "Andere Adresse"),
        ("34-text", "text", ["Text von Anna Berger", "https://hilfe.example.com/vpn", "Kopieren", "Text an Anna Berger senden", "Senden"], nil),
        ("35-text-long", "text-long", ["Alles anzeigen", "Kopieren"], "Senden"),
        ("36-text-sent", "text-sent", ["Der Text ist angekommen"], "Kopieren"),
        ("37-text-failed", "text-failed", ["Der Text ist nicht angekommen"], nil),
        ("28-sharing-ended", "sharing-ended", ["Die Freigabe ist beendet", "Bildschirm freigeben"], nil),
    ]

    /// A server that is the wrong one, or that does not take this device: nothing else on the page leads away from it, also for whoever came with a link.
    private let leadsAway = (button: "Andere Adresse", from: ["unreachable", "busy", "nowhere", "blocked", "own-network", "not-secure", "invited", "ready"])

    private func launch(_ state: String, look: String = "light", largest: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        if largest { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchEnvironment["QUICKDESK_DEMO"] = state
        app.launchEnvironment["QUICKDESK_APPEARANCE"] = look
        app.launch(for: self)
        return app
    }

    private func text(_ app: XCUIApplication, _ part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func expect(_ element: XCUIElement, _ app: XCUIApplication, _ name: String, timeout: TimeInterval = 15) {
        guard !element.waitForExistence(timeout: timeout) else { return }
        shot(app, name + "-failed")
        if let folder = environment["SCREENSHOT_DIR"] {
            try? app.debugDescription.write(toFile: folder + "/" + name + "-failed.txt", atomically: true, encoding: .utf8)
        }
        XCTFail("\(name): \(element) did not appear")
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = environment["SCREENSHOT_DIR"], !folder.isEmpty {
            try? IPadScreenshotCase.upright(screenshot).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }

    /// Everything to tap on is big enough for a finger (44 points).
    private func expectTappable(_ app: XCUIApplication, _ name: String) {
        for button in app.buttons.allElementsBoundByIndex + app.links.allElementsBoundByIndex where button.exists {
            let size = button.frame.size
            XCTAssertGreaterThanOrEqual(size.height, 43.5, "\(name): \(button.label) is \(size) big")
            XCTAssertGreaterThanOrEqual(size.width, 43.5, "\(name): \(button.label) is \(size) big")
        }
    }

    private func tour(_ look: String, _ suffix: String) {
        for page in pages {
            let app = launch(page.state, look: look)
            for there in page.there { expect(text(app, there), app, page.name) }
            if let not = page.notThere { XCTAssertFalse(app.buttons[not].exists, "\(page.name): “\(not)” has no business here") }
            if leadsAway.from.contains(page.state) { XCTAssertTrue(app.buttons[leadsAway.button].exists, "\(page.name): a dead end") }
            expectTappable(app, page.name)
            sleep(1)
            shot(app, page.name + suffix)
        }
    }

    func test1Light() { tour("light", "") }

    func test2Dark() { tour("dark", "-dark") }

    /// What the form says about what the person typed. 127.0.0.1:1 is this device itself, where nothing answers.
    func test3Typing() {
        let app = launch("address")
        let field = app.textFields["address"]
        expect(field, app, "30-typed-nonsense")
        XCTAssertFalse(app.buttons["Verbinden"].isEnabled, "nothing to connect to yet")
        // a finger that lands just above the field: it is 34 points high, and 44 count
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: -4)).tap()
        field.typeText("mein support\n")
        expect(text(app, "Das ist weder ein Link noch eine Adresse"), app, "30-typed-nonsense")
        shot(app, "30-typed-nonsense")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12))
        XCTAssertFalse(text(app, "Das ist weder ein Link noch eine Adresse").exists, "the person is correcting it")
        field.typeText("quickdesk://open/abc\n")
        expect(text(app, "Dieser Link ist unvollständig"), app, "33-typed-cut-link")
        shot(app, "33-typed-cut-link")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20))
        field.typeText("127.0.0.1:1\n")
        expect(text(app, "Prüfen Sie die Adresse und Ihre Internetverbindung"), app, "31-typed-no-server")
        sleep(1)
        shot(app, "31-typed-no-server")
    }

    /// The end of the page: who made it, the links, version and build.
    func test4About() {
        let app = launch("ready")
        expect(text(app, "Nennen Sie Ihrem Support ID und Kennwort"), app, "32-about")
        app.swipeUp()
        app.swipeUp()
        sleep(1)
        for link in ["Datenschutzerklärung", "Hilfe und Support", "Impressum"] { XCTAssertTrue(text(app, link).isHittable, link) }
        XCTAssertTrue(app.staticTexts["version"].label.hasPrefix("QuickDesk iOS "))
        shot(app, "32-about")
    }

    /// The largest text, and the device on its side: nothing is cut, and the question keeps its two buttons in sight.
    func test5LargeAndAcross() {
        for (state, there) in [("address", "MatDesk-Server verwenden"), ("ready", "Bildschirm freigeben"), ("watched", "sieht Ihren Bildschirm"), ("blocked", "Zugang gesperrt"),
                               ("text", "Text von Anna Berger"), ("text-failed", "nicht angekommen")] {
            let app = launch(state, largest: true)
            expect(text(app, there), app, "40-largest-" + state)
            expectTappable(app, "40-largest-" + state)
            sleep(1)
            shot(app, "40-largest-" + state)
            app.swipeUp()
            sleep(1)
            shot(app, "41-largest-" + state + "-below")
            guard let below = ["ready": "Bildschirm freigeben", "text": "Kopieren", "text-failed": "Senden"][state] else { continue }
            // two texts are two "Copy" buttons, and the upper one is already behind the red bar: the lowest counts
            let all = app.buttons.matching(identifier: below)
            let button = all.element(boundBy: max(0, all.count - 1))
            for _ in 0..<8 where !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.isHittable, state)
            sleep(1)
            shot(app, "41-largest-" + state + (state == "ready" ? "-share" : "-button"))
        }
        for largest in [false, true] {
            let app = launch("question", largest: largest)
            for (across, name) in [(false, "upright"), (true, "across")] where largest || across {
                XCUIDevice.shared.orientation = across ? .landscapeLeft : .portrait
                sleep(2)
                let picture = "42-question-\(name)" + (largest ? "-largest" : "")
                expect(text(app, "Darf jemand Ihren Bildschirm ansehen?"), app, picture)
                XCTAssertTrue(app.buttons["Ablehnen"].isHittable, picture)
                XCTAssertTrue(app.buttons["Zulassen"].isHittable, picture)
                shot(app, picture)
                guard largest else { continue }
                // the rest of the sentence, with the address
                app.swipeUp()
                sleep(1)
                shot(app, picture + "-below")
                XCTAssertTrue(app.buttons["Ablehnen"].isHittable, picture)
                app.swipeDown()
            }
            XCUIDevice.shared.orientation = .portrait
        }
        let app = launch("watched")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        expect(text(app, "sieht Ihren Bildschirm"), app, "43-watched-across")
        shot(app, "43-watched-across")
    }
}
