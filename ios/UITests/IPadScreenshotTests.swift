import MatTestSupport
import XCTest

/// QuickDesk on an iPad (on an iPad simulator only): across and upright, no page wider than one can read.
final class IPadScreenshotTests: IPadScreenshotCase {
    override var prefix: String { "QUICKDESK_" }

    // MatTestSupport starts the app
    override class func setUp() {
        super.setUp()
        _ = XCUIApplication.noWaitForCrashReports
    }

    private func text(_ app: XCUIApplication, _ part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private let pages = [
        ("address", "MatDesk-Server verwenden"), ("ready", "Bildschirm freigeben"), ("invited", "Ihr Support meldet sich bei Ihnen"),
        ("question", "Darf jemand Ihren Bildschirm ansehen?"), ("watched", "Anna Berger sieht Ihren Bildschirm"), ("nowhere", "antwortet kein Server für QuickDesk"),
    ]

    private func tour(_ look: String, across: Bool, _ suffix: String) {
        XCUIDevice.shared.orientation = across ? .landscapeLeft : .portrait
        for (state, there) in pages {
            let app = launch(look, extra: ["QUICKDESK_DEMO": state])
            let name = "50-ipad-" + state + suffix
            expect(text(app, there), in: app, name)
            for button in ["Bildschirm freigeben", "Ablehnen", "MatDesk-Server verwenden"] where app.buttons[button].exists {
                XCTAssertLessThanOrEqual(app.buttons[button].frame.width, 560, "\(name): \(button)")
            }
            sleep(2)
            shot(app, name)
        }
    }

    func test1Across() { tour("light", across: true, "-across") }

    func test2Upright() { tour("dark", across: false, "-upright-dark") }
}
