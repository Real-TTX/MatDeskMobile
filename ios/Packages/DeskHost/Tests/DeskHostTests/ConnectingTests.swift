import XCTest
@testable import DeskHost

/// The host's way to its server: what an answer means, how long it waits until the next attempt, and that no attempt leaves anything behind.
final class ConnectingTests: XCTestCase {
    private func configuration(_ server: URL, token: String? = "mdq_old") -> HostConfig {
        HostConfig(target: QuickDeskTarget(server: server, invite: "K7Q2"), deviceName: "iPhone", device: "phone", version: "0.1.0", password: "Ab3xYz", pcKey: nil,
                   registration: token.map { QuickRegistration(deskId: "123456789", attachToken: $0, expiresIfIdle: 120) }, screen: PixelSize(width: 320, height: 640))
    }

    /// What a host did: its sockets, its pauses, the states it told.
    private final class Log: @unchecked Sendable {
        private final class Weak { weak var socket: HostSocket?; init(_ socket: HostSocket) { self.socket = socket } }
        private let lock = NSLock()
        private var made: [Weak] = []
        private var waited: [UInt64] = []
        private var told: [HostStatus] = []

        var sockets: Int { lock.withLock { made.count } }
        var alive: Int { lock.withLock { made.filter { $0.socket != nil }.count } }
        var pauses: [UInt64] { lock.withLock { waited } }
        var states: [HostStatus] { lock.withLock { told } }

        func watch(_ host: QuickDeskHost) {
            host.makeSocket = { let socket = HostSocket(); self.lock.withLock { self.made.append(Weak(socket)) }; return socket }
            host.wait = { pause in self.lock.withLock { self.waited.append(pause) } }
            host.changed = { status in self.lock.withLock { self.told.append(status) } }
        }
    }

    /// Hours without a network, the broadcast goes on: twenty attempts left twenty sockets with their URLSessions behind.
    func testAnAttemptThatFailsLeavesNothingBehindAndThePauseGrows() async throws {
        let log = Log()
        // nothing listens there
        let host = QuickDeskHost(config: configuration(URL(string: "http://127.0.0.1:1")!)) { _ in false }
        log.watch(host)
        host.mayConnect = { log.sockets < 20 }
        await host.run()
        XCTAssertEqual(log.sockets, 20)
        XCTAssertEqual(log.pauses, [1, 2, 4, 8] + Array(repeating: 15, count: 16))
        XCTAssertEqual(Set(log.states.filter { $0.phase == .reconnecting }.map(\.problem)), [QuickDeskHost.unreachable])
        XCTAssertEqual(host.status.phase, .stopped)
        try await until("the end of all sockets") { log.alive <= 1 }
    }

    /// The server restarted: a new token at once, the supporter waits. But one that does not know the token it just gave out is not asked without a pause.
    func testAForgottenTokenIsReplacedAtOnceButNotOverAndOver() async throws {
        let server = try WebServer { $0.hasPrefix("POST") ? (200, #"{"deskId":"123456789","attachToken":"mdq_new","expiresIfIdle":120}"#) : (401, "") }
        defer { server.stop() }
        let log = Log()
        let host = QuickDeskHost(config: configuration(try await server.start())) { _ in false }
        log.watch(host)
        host.mayConnect = { log.pauses.count < 3 }
        await host.run()
        let attach = "GET " + DeskServerAPI.attachPath, register = "POST " + DeskServerAPI.quickPath
        XCTAssertEqual(server.requests, [attach, register, attach, register, attach, register, attach])
        XCTAssertEqual(log.pauses, [1, 2, 4])
    }

    /// The server restarted while the screen was shared, and the invitation has run out meanwhile: nobody will ever watch. The host says so and ends (SampleHandler then
    /// ends the broadcast).
    func testARefusalAfterAForgottenTokenEndsTheHost() async throws {
        let server = try WebServer { $0.hasPrefix("POST") ? (403, #"{"error":"invite_unknown"}"#) : (401, "") }
        defer { server.stop() }
        let host = QuickDeskHost(config: configuration(try await server.start())) { _ in false }
        await host.run()
        XCTAssertEqual(host.status.phase, .failed)
        XCTAssertEqual(host.status.problem, "invite_unknown")
        XCTAssertEqual(server.requests.count, 2, "asked once")
    }

    /// A wrong address: asking for ever does not help.
    func testAnAddressWithoutADeskServerEndsTheHost() async throws {
        let server = try WebServer { _ in (404, "<html>Not found</html>") }
        defer { server.stop() }
        let host = QuickDeskHost(config: configuration(try await server.start(), token: nil)) { _ in false }
        await host.run()
        XCTAssertEqual(host.status.phase, .failed)
        XCTAssertEqual(host.status.problem, QuickDeskHost.noDeskServer)
        XCTAssertEqual(server.requests, ["GET " + DeskServerAPI.infoPath], "a website hears neither the name of this device nor the invitation")
    }

    /// QuickDesk was opened without a network, so nobody has asked yet who is there: this host does, once, before it says who it is.
    func testAHostWithoutAnIdAsksFirstWhoIsThere() async throws {
        let info = "GET " + DeskServerAPI.infoPath, register = "POST " + DeskServerAPI.quickPath, attach = "GET " + DeskServerAPI.attachPath
        let server = try WebServer { request in
            switch request {
            case info: (200, #"{"api":1,"kind":"desk","name":"Support","version":"0.89.0","quickDesk":true}"#)
            case register: (200, #"{"deskId":"123456789","attachToken":"mdq_new","expiresIfIdle":120}"#)
            default: (401, "")
            }
        }
        defer { server.stop() }
        let log = Log()
        let host = QuickDeskHost(config: configuration(try await server.start(), token: nil)) { _ in false }
        log.watch(host)
        host.mayConnect = { log.pauses.isEmpty }
        await host.run()
        XCTAssertEqual(server.requests, [info, register, attach])
    }

    /// The same answer of a server that took this device before: its proxy speaks for it while it starts again.
    func testAKnownServerIsAskedOnWhateverStandsInForIt() async throws {
        let server = try WebServer { $0.hasPrefix("POST") ? (404, "") : (401, "") }
        defer { server.stop() }
        let log = Log()
        let host = QuickDeskHost(config: configuration(try await server.start())) { _ in false }
        log.watch(host)
        host.mayConnect = { log.pauses.count < 3 }
        await host.run()
        XCTAssertEqual(log.pauses, [1, 2, 4])
        XCTAssertFalse(log.states.contains { $0.phase == .failed })
        XCTAssertTrue(log.states.contains { $0.phase == .reconnecting && $0.problem == QuickDeskHost.unreachable })
    }

    // ---- what an answer means ----

    func testAWebsiteIsNoDeskServer() async throws {
        for (status, body) in [(404, "Not found"), (405, ""), (401, ""), (403, "<html>Forbidden</html>"), (200, "<html>Welcome</html>"), (200, #"{"ok":true}"#)] {
            let seen = try await answers(status, body)
            XCTAssertEqual(seen.info, .noDeskServer, "\(status) \(body)")
            XCTAssertEqual(seen.registration, .noDeskServer, "\(status) \(body)")
        }
        XCTAssertEqual(RegistrationError.of(status: 404, word: "not_found"), .noDeskServer, "another service that names its errors too")
    }

    func testWhatPassesIsTriedAgain() async throws {
        for status in [429, 502, 503] {
            let seen = try await answers(status, "<html>Later</html>")
            XCTAssertEqual(seen.info, .retry("http_\(status)"))
            XCTAssertEqual(seen.registration, .retry("http_\(status)"))
        }
        XCTAssertEqual(RegistrationError.of(status: 503, word: "too_many_hosts"), .retry("too_many_hosts"))
        XCTAssertEqual(RegistrationError.of(status: 409, word: "id_in_use"), .retry("id_in_use"), "register asks again without the key")
        XCTAssertEqual(RegistrationError.of(status: 403, word: "quickdesk_off"), .refused("quickdesk_off"))
    }

    /// iOS says why it does not trust a server. That is neither a typo nor a network that is gone, and the person cannot change it.
    func testAServerIOSDoesNotTrustIsNotUnreachable() {
        for code in [URLError.Code.secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
                     .serverCertificateNotYetValid] {
            XCTAssertEqual(RegistrationError.of(URLError(code)), .notSecure, "\(code)")
            XCTAssertEqual(RegistrationError.of(NSError(domain: NSURLErrorDomain, code: code.rawValue)), .notSecure, "as URLSession gives it: \(code)")
        }
        for code in [URLError.Code.cannotConnectToHost, .cannotFindHost, .timedOut, .notConnectedToInternet, .networkConnectionLost] {
            XCTAssertEqual(RegistrationError.of(URLError(code)), .unreachable, "\(code)")
        }
        XCTAssertEqual(RegistrationError.of(HostSocketError.closed), .unreachable)
        XCTAssertEqual(RegistrationError.of(RegistrationError.noDeskServer), .noDeskServer)
    }

    /// Really over the wire, here with a server that does not know https at all: the person read "check your internet connection", and no connection would have helped. The
    /// host goes on trying - a certificate gets renewed.
    func testAServerWithoutASecureConnectionIsSaid() async throws {
        let server = try WebServer { _ in (200, "") }
        defer { server.stop() }
        let address = try await server.start().absoluteString
        let secure = try XCTUnwrap(URL(string: address.replacingOccurrences(of: "http:", with: "https:")))
        do {
            _ = try await DeskServerAPI(server: secure).info()
            XCTFail("nobody answers over https there")
        } catch {
            XCTAssertEqual(error as? RegistrationError, .notSecure)
        }
        // with a token the host opens its socket at once, without one it asks for the server first
        for token in ["mdq_old", nil] {
            let log = Log()
            let host = QuickDeskHost(config: configuration(secure, token: token)) { _ in false }
            log.watch(host)
            host.mayConnect = { log.pauses.count < 3 }
            await host.run()
            XCTAssertEqual(Set(log.states.filter { $0.phase == .reconnecting }.map(\.problem)), [QuickDeskHost.notSecure], token ?? "without a token")
            XCTAssertEqual(log.pauses, [1, 2, 4], token ?? "without a token")
        }
    }

    /// The shipped app must not take a server for a website because it says less, or more, than today.
    func testADeskServerThatSaysLessIsStillOne() throws {
        let short = try JSONDecoder().decode(DeskInfo.self, from: Data(#"{"api":2,"name":"Support","mood":"good"}"#.utf8))
        XCTAssertEqual(short.name, "Support")
        XCTAssertEqual(short.features, [])
        XCTAssertThrowsError(try JSONDecoder().decode(DeskInfo.self, from: Data(#"{"name":"Shop","version":"1.0"}"#.utf8)), "another service")
    }

    private func answers(_ status: Int, _ body: String) async throws -> (info: RegistrationError?, registration: RegistrationError?) {
        let server = try WebServer { _ in (status, body) }
        defer { server.stop() }
        let api = DeskServerAPI(server: try await server.start())
        var seen: (info: RegistrationError?, registration: RegistrationError?) = (nil, nil)
        do { _ = try await api.info() } catch { seen.info = error as? RegistrationError }
        do {
            _ = try await api.register(name: "iPhone", version: "0.1.0", device: "phone", target: QuickDeskTarget(server: api.server, invite: "K7Q2"), pcKey: nil)
        } catch {
            seen.registration = error as? RegistrationError
        }
        return seen
    }

    // ---- the hello ----

    /// docs/HOST-WIRE.md › 5 lists them, and the server reads every word: without "viewonly" it offers control, without "handover" the session ends when the broadcast
    /// takes over. A change here is a change of the wire.
    func testTheHelloSaysWhatThisHostCan() {
        XCTAssertEqual(QuickDeskHost.deskFeatures, ["viewmode", "viewonly", "handover", "text"])
        let host = QuickDeskHost(config: configuration(QuickDeskTarget.masterURL)) { _ in false }
        XCTAssertEqual(host.hello().data?["deskFeatures"] as? [String], QuickDeskHost.deskFeatures)
    }
}
