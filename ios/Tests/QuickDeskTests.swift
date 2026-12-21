import DeskHost
import SwiftUI
import XCTest
@testable import QuickDesk

final class QuickDeskTests: XCTestCase {
    func testTheIdIsShownInThreeGroups() {
        XCTAssertEqual(DeskIdFormat.format("123456789"), "123 456 789")
        XCTAssertEqual(DeskIdFormat.format("12345"), "12345")
    }

    @MainActor
    func testEveryRefusalOfTheServerHasASentence() {
        for word in ["quickdesk_off", "invite_required", "invite_unknown", "organisation_blocked", "anything"] {
            XCTAssertFalse(AppModel.explain(word).isEmpty)
        }
    }

    func testTheDeviceKeepsItsIdAndTheServerOnlySeesTheKey() {
        let id = DeviceIdentity.id
        XCTAssertEqual(DeviceIdentity.id, id, "made once, then read from the keychain")
        let key = PcKey.compute(machineId: id, server: QuickDeskTarget.masterURL)
        XCTAssertEqual(key?.count, PcKey.length)
        XCTAssertFalse(key?.contains(id) ?? true)
    }

    @MainActor
    func testTheScreenStaysOnDuringASessionAndForAWhileWhenWaiting() {
        let long = AppModel.waitsAwake + 1
        XCTAssertTrue(AppModel.staysAwake(active: true, busy: true, waiting: false, frontFor: long), "sharing, asked or allowed: as long as it takes")
        XCTAssertTrue(AppModel.staysAwake(active: true, busy: false, waiting: true, frontFor: 60))
        XCTAssertFalse(AppModel.staysAwake(active: true, busy: false, waiting: true, frontFor: long), "a forgotten QuickDesk does not empty the battery")
        XCTAssertFalse(AppModel.staysAwake(active: false, busy: true, waiting: true, frontFor: 1), "not in front: iOS does not let it")
    }

    func testADesignAccentIsTakenPerMode() {
        XCTAssertNotNil(DeskColors.accent(nil, dark: false))
    }

    /// 21.12.2026 the button did nothing: the picker's own button sat at an endless place with no size. Now ours takes the tap and presses
    /// the picker's – the system's sheet itself does not open in the simulator (no ReplayKit there), so this checks the way to it.
    @MainActor
    func testShareScreenPressesTheButtonOfTheSystemsPicker() throws {
        let host = UIHostingController(rootView: BroadcastButton().frame(width: 330, height: 52))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        var stack: [UIView] = [host.view]
        var found: BroadcastButtonView?
        while let view = stack.popLast(), found == nil { found = view as? BroadcastButtonView; stack += view.subviews }
        let view = try XCTUnwrap(found)
        XCTAssertEqual(view.picker.preferredExtension, BroadcastButtonView.extensionId)
        let inner = try XCTUnwrap(view.pickerButtons.first, "the picker has its button")
        XCTAssertEqual(inner.frame, view.picker.bounds, "over the whole area, not at an endless place")
        XCTAssertEqual(view.bounds.size, CGSize(width: 330, height: 52))
        let center = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        XCTAssertTrue(window.hitTest(center, with: nil) === view.button, "a tap lands on our button")
        let listened = inner.allTargets.flatMap { inner.actions(forTarget: $0, forControlEvent: inner.allControlEvents) ?? [] }
        XCTAssertFalse(listened.isEmpty, "the picker's button listens to the events ours sends it")
    }
}
