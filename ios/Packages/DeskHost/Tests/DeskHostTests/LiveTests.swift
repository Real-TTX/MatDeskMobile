import XCTest
@testable import DeskHost

/// Against a real desk server (QUICKDESK_LIVE_SERVER, e.g. https://desk.matcloud.info): the host registers, attaches, says its hello and stays online - the server would
/// close a socket whose hello it refuses. Skipped without the variable (scripts/build.sh package passes QUICKDESK_* on).
final class LiveTests: XCTestCase {
    func testTheHostRegistersAttachesAndStaysOnline() async throws {
        guard let address = ProcessInfo.processInfo.environment["QUICKDESK_LIVE_SERVER"], let server = URL(string: address) else {
            throw XCTSkip("QUICKDESK_LIVE_SERVER is not set")
        }
        let config = HostConfig(target: QuickDeskTarget(server: server), deviceName: "QuickDesk Test (CI)", device: "phone", version: "0.1.0-test",
                                password: DeskHandshake.newPassword(), pcKey: nil, registration: nil, screen: PixelSize(width: 1179, height: 2556))
        let host = QuickDeskHost(config: config) { _ in false }
        let online = expectation(description: "online")
        online.assertForOverFulfill = false
        let seen = Seen()
        host.changed = { status in
            if status.phase == .online { seen.online = true; online.fulfill() }
            if status.phase == .failed { seen.problem = status.problem; online.fulfill() }
        }
        let running = Task { await host.run() }
        await fulfillment(of: [online], timeout: 30)
        XCTAssertNil(seen.problem, "the server refused: \(seen.problem ?? "")")
        let id = try XCTUnwrap(host.status.deskId)
        XCTAssertEqual(id.count, 9)
        print("live desk id: \(id)")
        // still online after a few seconds: the hello was taken
        try await Task.sleep(nanoseconds: 5_000_000_000)
        XCTAssertEqual(host.status.phase, .online)
        running.cancel()
        _ = await running.value
    }
}

final class Seen: @unchecked Sendable {
    var online = false
    var problem: String?
}
