import MatTestSupport
import XCTest

/// QuickDesk in all its states, on the phone and on the iPad, at the top of the page, with its rows scrolled under the red bar, and at its end: no two controls lie
/// over one another, none is cut off at the edge (user 26.12.2026, first in MatDo: "teilweise sind die buttons in der ios app übereinander oder an der falschen
/// stelle"). What is wrong is said by `LayoutCheck`; all of it at the end, not only the first.
final class LayoutTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var wrong: [String] = []
    private var prefix = ""

    override func setUp() {
        _ = Self.noWaitForSpringBoard
        continueAfterFailure = true
        wrong = []
    }

    /// On the iPad XCTest waited 60 s for SpringBoard before every step while the question covers the screen ("App animations complete notification not received",
    /// measured 26.12.2026: 8 minutes for `test6Question`, 17 for `test7LongNames`), though the app is quiet at once: SpringBoard counts as quiet there.
    private static let noWaitForSpringBoard: Void = {
        typealias Wait = @convention(c) (AnyObject, Selector, Bool, Bool) -> Bool
        let selector = NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:isPreEvent:")
        guard UIDevice.current.userInterfaceIdiom == .pad, let process = NSClassFromString("XCUIApplicationProcess"),
              let method = class_getInstanceMethod(process, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: Wait.self)
        let wait: @convention(block) (NSObject, Bool, Bool) -> Bool = { process, animations, isPreEvent in
            let bundle = NSSelectorFromString("bundleID")
            if process.responds(to: bundle), process.perform(bundle)?.takeUnretainedValue() as? String == "com.apple.springboard" { return true }
            return original(process, selector, animations, isPreEvent)
        }
        method_setImplementation(method, imp_implementationWithBlock(wait))
    }()

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(wrong.isEmpty, "\n" + wrong.joined(separator: "\n"))
    }

    // each a start of its own: together they would take longer than a test may on a busy Mac
    func test1Address() { address("a", Self.usual) }
    func test2NoServer() { noServer("a", Self.usual) }
    func test3Ready() { ready("a", Self.usual) }
    func test4Sharing() { sharing("a", Self.usual) }
    func test5Texts() { texts("a", Self.usual) }
    func test6Question() { question("a", Self.usual) }
    func test7LongNames() { longNames("a", Self.usual) }
    func test8Turned() { turned("a", Self.usual) }
    func test11AddressLargeLetters() { address("b", Self.large) }
    func test12NoServerLargeLetters() { noServer("b", Self.large) }
    func test13ReadyLargeLetters() { ready("b", Self.large) }
    func test14SharingLargeLetters() { sharing("b", Self.large) }
    func test15TextsLargeLetters() { texts("b", Self.large) }
    func test16QuestionLargeLetters() { question("b", Self.large) }
    func test17LongNamesLargeLetters() { longNames("b", Self.large) }
    func test18TurnedLargeLetters() { turned("b", Self.large) }

    private static let usual = "UICTContentSizeCategoryL", large = "UICTContentSizeCategoryAccessibilityM"
    private static let longName = "Maximiliane Hohenstein-Schwarzenberger"

    /// `there`: a text that has to be there before anything is looked at.
    private func launch(_ state: String, _ size: String, _ there: String, name: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-UIPreferredContentSizeCategoryName", size]
        app.launchEnvironment["QUICKDESK_DEMO"] = state
        app.launchEnvironment["QUICKDESK_DEMO_NAME"] = name
        app.launchEnvironment["QUICKDESK_APPEARANCE"] = environment["QUICKDESK_APPEARANCE"] ?? "light"
        app.launch(for: self)
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        XCTAssertTrue(text(app, there).waitForExistence(timeout: 30), "\(state): \(there)")
        return app
    }

    // MARK: the states

    private func address(_ prefix: String, _ size: String) {
        self.prefix = prefix
        var app = launch("return", size, "MatDesk-Server verwenden")
        look(app, "10-address", steps: 2)
        toTop(app)
        let field = app.textFields["address"]
        reach(app, field)
        field.tap()
        field.typeText("mein support\n")
        XCTAssertTrue(text(app, "Das ist weder ein Link noch eine Adresse").waitForExistence(timeout: 10))
        look(app, "11-typed", steps: 2)
        app = launch("broken", size, "Dieser Link ist unvollständig")
        look(app, "12-broken-link", steps: 1)
        app = launch("connecting", size, "Verbinde mit dem Server")
        look(app, "13-connecting", steps: 1)
    }

    private func noServer(_ prefix: String, _ size: String) {
        self.prefix = prefix
        look(launch("unreachable", size, "ist nicht erreichbar"), "20-unreachable")
        look(launch("own-network", size, "Prüfen Sie Ihr WLAN"), "21-own-network", steps: 2)
        look(launch("not-secure", size, "nicht sicher verbinden"), "22-not-secure", steps: 1)
        look(launch("busy", size, "gerade beschäftigt"), "23-busy", steps: 1)
        look(launch("nowhere", size, "antwortet kein Server für QuickDesk"), "24-nowhere", steps: 2)
        look(launch("blocked", size, "hat diesen Zugang gesperrt"), "25-blocked", steps: 2)
    }

    private func ready(_ prefix: String, _ size: String) {
        self.prefix = prefix
        look(launch("ready", size, "Bereit."), "30-ready")
        look(launch("invited", size, "Ihr Support meldet sich bei Ihnen"), "31-invited")
        look(launch("lost", size, "QuickDesk muss geöffnet bleiben"), "32-lost", steps: 2)
        look(launch("allowed", size, "Doch nicht freigeben"), "33-allowed", steps: 2)
        look(launch("sharing-ended", size, "Die Freigabe ist beendet"), "34-sharing-ended", steps: 1)
    }

    private func sharing(_ prefix: String, _ size: String) {
        self.prefix = prefix
        look(launch("sharing", size, "Die Freigabe läuft"), "40-sharing", steps: 2)
        look(launch("expected", size, "Die Verbindung ist abgebrochen"), "41-expected", steps: 2)
        look(launch("watched", size, "sieht Ihren Bildschirm"), "42-watched")
        look(launch("silent", size, "Mitteilungen sind aus"), "43-notifications-off", steps: 2)
        look(launch("refused", size, "Freigabe beenden"), "44-refused", steps: 2)
        look(launch("supporter-left", size, "ist nicht mehr verbunden"), "45-supporter-left", steps: 2)
    }

    private func texts(_ prefix: String, _ size: String) {
        self.prefix = prefix
        look(launch("text", size, "Text von Anna Berger"), "50-text")
        var app = launch("text-long", size, "Alles anzeigen")
        look(app, "51-text-long", steps: 2)
        toTop(app)
        let all = app.buttons["Alles anzeigen"]
        reach(app, all)
        all.tap()
        look(app, "52-text-all")
        look(launch("text-sent", size, "Der Text ist angekommen"), "53-text-sent", steps: 2)
        app = launch("text-failed", size, "Der Text ist nicht angekommen")
        look(app, "54-text-failed", steps: 2)
        // with the keyboard on the screen
        let draft = app.descendants(matching: .any).matching(identifier: "draft").firstMatch
        toTop(app)
        reach(app, draft)
        draft.tap()
        look(app, "55-typing")
        // Return is a new line in this field: "Senden" is the only way on
        let send = app.buttons["Senden"], keys = app.keyboards.firstMatch
        if keys.waitForExistence(timeout: 5) { XCTAssertLessThanOrEqual(send.frame.maxY, keys.frame.minY + 1, "the keyboard covers the button") }
        look(app, "56-typing", steps: 2)
    }

    private func question(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let app = launch("question", size, "Darf jemand Ihren Bildschirm ansehen?")
        look(app, "60-question")
        for button in ["Ablehnen", "Zulassen"] { XCTAssertTrue(app.buttons[button].isHittable, button) }
        app.buttons["Ablehnen"].tap()
        XCTAssertTrue(text(app, "Bereit.").waitForExistence(timeout: 10))
        look(app, "61-declined", steps: 1)
    }

    private func longNames(_ prefix: String, _ size: String) {
        self.prefix = prefix
        let name = Self.longName
        look(launch("watched", size, name, name: name), "70-watched", steps: 2)
        look(launch("invited", size, name, name: name), "71-invited")
        look(launch("question", size, name, name: name), "72-question")
        look(launch("text", size, name, name: name), "73-text", steps: 2)
        look(launch("unreachable", size, "ist nicht erreichbar", name: name), "74-unreachable", steps: 2)
    }

    /// The phone held across, the iPad upright.
    private func turned(_ prefix: String, _ size: String) {
        self.prefix = prefix
        for (state, there, name) in [("return", "MatDesk-Server verwenden", "80-address"), ("ready", "Bereit.", "81-ready"), ("watched", "sieht Ihren Bildschirm", "82-watched"),
                                     ("text", "Text von Anna Berger", "83-text"), ("question", "Darf jemand Ihren Bildschirm ansehen?", "84-question")] {
            let app = launch(state, size, there)
            XCUIDevice.shared.orientation = isPad ? .portrait : .landscapeLeft
            sleep(2)
            look(app, name, steps: 2)
        }
    }

    // MARK: helpers

    private func text(_ app: XCUIApplication, _ part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func toTop(_ app: XCUIApplication) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        for _ in 0..<3 { from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 300)), withVelocity: .fast, thenHoldForDuration: 0) }
        sleep(1)
    }

    /// Draws the page up until the element stands clear of the edges.
    private func reach(_ app: XCUIApplication, _ element: XCUIElement) {
        let window = app.windows.firstMatch.frame
        for _ in 0..<8 where !(element.exists && element.isHittable && element.frame.maxY < window.height * 0.9) {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -window.height * 0.3)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
    }

    /// The page as it opens, a little scrolled (the rows under the bar) and at its end.
    private func look(_ app: XCUIApplication, _ name: String, steps: Int = 3) {
        sleep(1)
        check(app, name)
        guard steps > 1 else { return }
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -130)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        check(app, name + "-scrolled")
        guard steps > 2 else { return }
        for _ in 0..<4 { from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -400)), withVelocity: .fast, thenHoldForDuration: 0) }
        sleep(1)
        check(app, name + "-end")
    }

    private func check(_ app: XCUIApplication, _ name: String) {
        let name = "\(isPad ? "ipad-" : "")\(environment["QUICKDESK_APPEARANCE"] == "dark" ? "dark-" : "")\(prefix)\(name)"
        let picture = XCUIScreen.main.screenshot()
        if let folder = environment["SCREENSHOT_DIR"], !folder.isEmpty {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? IPadScreenshotCase.upright(picture).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
            LayoutCheck.write(app, name, to: folder)
        }
        guard let findings = try? LayoutCheck.findings(in: app) else { return XCTFail("\(name): no snapshot") }
        wrong += findings.filter(\.isWrong).map { "\(name) – \($0)" }
    }
}
