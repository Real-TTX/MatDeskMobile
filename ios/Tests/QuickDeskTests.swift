import DeskHost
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

    func testADesignAccentIsTakenPerMode() {
        XCTAssertNotNil(DeskColors.accent(nil, dark: false))
    }
}
