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

    /// After a restart the server has forgotten the token (401 on the attach): the host registers again with the same PcKey and gets its id back.
    func testAForgottenTokenIsRegisteredAgainWithTheSamePcKey() async throws {
        guard let address = ProcessInfo.processInfo.environment["QUICKDESK_LIVE_SERVER"], let server = URL(string: address) else {
            throw XCTSkip("QUICKDESK_LIVE_SERVER is not set")
        }
        let target = QuickDeskTarget(server: server)
        let pcKey = PcKey.compute(machineId: UUID().uuidString, server: server)
        let first = try await DeskServerAPI(server: server).register(name: "QuickDesk Test (CI)", version: "0.1.0-test", device: "phone", target: target, pcKey: pcKey).0
        var forgotten = first
        forgotten.attachToken = "mdq_" + String(repeating: "x", count: 43)
        let config = HostConfig(target: target, deviceName: "QuickDesk Test (CI)", device: "phone", version: "0.1.0-test", password: DeskHandshake.newPassword(),
                                pcKey: pcKey, registration: forgotten, screen: PixelSize(width: 1179, height: 2556))
        let host = QuickDeskHost(config: config, role: .app) { _ in false }
        let online = expectation(description: "online")
        online.assertForOverFulfill = false
        let seen = Seen()
        host.changed = { status in
            if status.phase == .online { seen.online = true; online.fulfill() }
            if status.phase == .failed { seen.problem = status.problem; online.fulfill() }
        }
        let running = Task { await host.run() }
        await fulfillment(of: [online], timeout: 30)
        XCTAssertNil(seen.problem)
        XCTAssertNotEqual(host.status.registration?.attachToken, forgotten.attachToken, "a new token after the 401")
        XCTAssertEqual(host.status.deskId, first.deskId, "the same id for the same PcKey")
        print("live: forgotten token for \(first.deskId) registered again as \(host.status.deskId ?? "-")")
        running.cancel()
        _ = await running.value
    }

    /// Texts both ways with a real supporter (Matgate step 17 C): the host says ID and password, allows whoever comes, sends every text back as "Echo: …" and is done once
    /// QUICKDESK_LIVE_TEXTS of them came and every answer arrived. Only against a server of one's own: this host lets everybody in.
    func testTextsGoBothWaysWithARealSupporter() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["QUICKDESK_LIVE_SERVER"], let server = URL(string: address), let count = environment["QUICKDESK_LIVE_TEXTS"].flatMap(Int.init) else {
            throw XCTSkip("QUICKDESK_LIVE_SERVER and QUICKDESK_LIVE_TEXTS are not set")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bridge = Bridge(folder: folder)
        let password = DeskHandshake.newPassword()
        let config = HostConfig(target: QuickDeskTarget(server: server), deviceName: "QuickDesk Test (CI)", device: "phone", version: "0.1.0-test",
                                password: password, pcKey: nil, registration: nil, screen: PixelSize(width: 590, height: 1278))
        let host = QuickDeskHost(config: config, bridge: bridge) { question in
            print("live question: \(question.viewer)")
            return true
        }
        let done = expectation(description: "every answer arrived")
        done.expectedFulfillmentCount = count
        host.textCame = { [weak host] viewer in
            guard let text = bridge.texts.first else { return }
            print("live text: \(text.text.count) characters from \(viewer)")
            host?.say(SessionText(text: "Echo: " + text.text, session: text.session, viewer: text.viewer))
        }
        let arrived = Arrived()
        host.changed = { status in
            if let sent = status.sent, sent.state == .received, arrived.isNew(sent.id) { done.fulfill() }
        }
        let running = Task { await host.run() }
        let picture = try picture(590, 1278)
        let screen = Task {
            var isSaid = false
            while !Task.isCancelled {
                if !isSaid, let id = host.status.deskId, host.status.phase == .online {
                    isSaid = true
                    print("live desk id: \(id) password: \(password)")
                    fflush(stdout)
                }
                if host.status.viewer != nil { host.submit(picture, orientation: .up) }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        await fulfillment(of: [done], timeout: 240)
        XCTAssertEqual(bridge.texts.count, count)
        // the supporter's page still has to look at the last one
        try await Task.sleep(nanoseconds: 3_000_000_000)
        screen.cancel()
        running.cancel()
        _ = await running.value
    }
}

final class Arrived: @unchecked Sendable {
    private let lock = NSLock()
    private var ids = Set<String>()
    func isNew(_ id: String) -> Bool { lock.withLock { ids.insert(id).inserted } }
}

final class Seen: @unchecked Sendable {
    var online = false
    var problem: String?
}
