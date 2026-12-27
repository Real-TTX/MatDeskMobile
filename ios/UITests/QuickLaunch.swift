import XCTest

extension XCUIApplication {
    /// Starts the app for a test. XCTest waits five minutes at the end of every UI test for crash reports that never come on the Mac mini (measured
    /// 24.12.2026: 310 s for a test of 5 s; neither the setting of the scheme nor the default for it shortens that): the wait is left out, and the end of the
    /// test looks itself whether the app still runs.
    func launch(for test: XCTestCase) {
        _ = Self.noWaitForCrashReports
        launch()
        test.addTeardownBlock {
            XCTAssertNotEqual(self.state, .notRunning, "the app ended by itself")
        }
    }

    /// In `setUp` too where a test may end without a start of the app (a live test left out) or MatTestSupport starts it.
    static let noWaitForCrashReports: Void = {
        let nothing: @convention(block) (AnyObject) -> Void = { _ in }
        if let method = class_getClassMethod(XCTestCase.self, NSSelectorFromString("waitForPendingCrashReports")) {
            method_setImplementation(method, imp_implementationWithBlock(nothing))
        }
    }()
}
