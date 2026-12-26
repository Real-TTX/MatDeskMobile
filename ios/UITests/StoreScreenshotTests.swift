import MatTestSupport
import XCTest

/// The raw pictures of the App Store (scripts/store-shots.sh, store/render.mjs): five of the made-up states of the tour (`QUICKDESK_DEMO`, AppModel.demo), in the language
/// asked for. Only scripts/store-shots.sh runs them.
final class StoreScreenshotTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var isEnglish: Bool { environment["SCREENSHOT_LANGUAGE"] == "en" }

    override func setUpWithError() throws {
        try XCTSkipUnless(environment["SCREENSHOT_CLASS"] == "StoreScreenshotTests", "the pictures of the App Store: scripts/store-shots.sh")
        continueAfterFailure = false
        // XCTest waits five minutes at the end of every UI test for crash reports that never come on the Mac mini
        let nothing: @convention(block) (AnyObject) -> Void = { _ in }
        if let method = class_getClassMethod(XCTestCase.self, NSSelectorFromString("waitForPendingCrashReports")) {
            method_setImplementation(method, imp_implementationWithBlock(nothing))
        }
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    func test1Ready() { picture("1-ready", "ready", isEnglish ? "Ready. Tell your support" : "Bereit. Nennen Sie Ihrem Support") }
    func test2Question() { picture("2-question", "question", isEnglish ? "Allow someone to view your screen?" : "Darf jemand Ihren Bildschirm ansehen?") }
    func test3Watched() { picture("3-watched", "watched", isEnglish ? "Anna Berger is viewing your screen" : "Anna Berger sieht Ihren Bildschirm") }
    func test4Text() { picture("4-text", "text", isEnglish ? "Text from Anna Berger" : "Text von Anna Berger") }
    func test5Invited() { picture("5-invited", "invited", isEnglish ? "Your support will get in touch" : "Ihr Support meldet sich bei Ihnen") }

    private func picture(_ name: String, _ state: String, _ there: String) {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(\(environment["SCREENSHOT_LANGUAGE"] ?? "de"))", "-AppleLocale", environment["SCREENSHOT_LOCALE"] ?? "de_DE"]
        app.launchEnvironment["QUICKDESK_DEMO"] = state
        app.launch()
        let text = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", there)).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 30), "\(name): “\(there)” is not there")
        sleep(2)
        guard let folder = environment["SCREENSHOT_DIR"] else { return }
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let file = URL(fileURLWithPath: folder).appendingPathComponent("store-\(device)-\(environment["SCREENSHOT_LANGUAGE"] ?? "de")-\(name).png")
        XCTAssertNoThrow(try IPadScreenshotCase.upright(XCUIScreen.main.screenshot()).write(to: file), "the picture was not saved: is the disk full?")
    }
}
