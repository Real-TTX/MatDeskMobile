import DeskHost
import ReplayKit
import UserNotifications

/// The broadcast extension: while the person shares the screen ("Bildschirmaufnahme" › QuickDesk), it is the desk host. It reads what the app prepared (Bridge.config),
/// connects, and asks every question through the app - the extension has no window: the app shows the question (when it is in front, at once; else a notification
/// brings it there). Without an answer within the time it is no - unless the person allowed this viewer in the app just before sharing (Bridge.approval, once). The picture
/// leaves the phone only for an accepted session. Its attach takes the connection over from the app's host.
final class SampleHandler: RPBroadcastSampleHandler, @unchecked Sendable {
    /// ReplayKit brings the pictures on a thread of its own, also while the sharing is just being ended on the main thread: `host` is what both use.
    private let lock = NSLock()
    private var current: QuickDeskHost?
    private var host: QuickDeskHost? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
    private var running: Task<Void, Never>?
    private var heartbeat: DispatchSourceTimer?
    private var writer: StatusWriter?
    private let bridge = Bridge()
    private let answers = AnswerBox()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        // an old configuration counts as none: iOS starts the broadcast from the Control Centre too, without the app (HostConfig.isFresh)
        guard let bridge, let config = bridge.config, config.isFresh() else {
            finish(String(localized: "Open QuickDesk first and start sharing there."))
            return
        }
        bridge.answer = nil
        let answers = self.answers
        answers.over = { session in SampleHandler.unnotify("question-\(session)") }
        let host = QuickDeskHost(config: config, role: .broadcast, bridge: bridge) { question in
            // allowed in the app a moment ago (before the screen was shared) and ended by the server when this host connected: this viewer is let in once without a second
            // question - the person may be in another app by now, so a notification says it
            if bridge.takeApproval(for: question) {
                SampleHandler.notify(SampleHandler.watching, String(localized: "\(SampleHandler.name(of: question)) is now viewing your screen."))
                return true
            }
            SampleHandler.notify(question)
            return await answers.wait(for: question.session, timeout: DeskHandshake.answerTime)
        }
        let writer = StatusWriter(bridge)
        host.changed = { [weak host] status in
            writer.write { host?.status }
            Bridge.post(.status)
            if status.viewer == nil { SampleHandler.unnotify(SampleHandler.watching) }
        }
        // the text itself is not in the notification: that one is on the locked screen, and in the picture
        host.textCame = { viewer in
            SampleHandler.notify(SampleHandler.text, String(localized: "\(SampleHandler.name(viewer)) has sent you a text. Tap here to read it."))
        }
        self.host = host
        self.writer = writer
        writer.write { host.status }
        Bridge.post(.status)

        bridge.observe(.answer) { [weak self] in
            guard let answer = self?.bridge?.takeAnswer() else { return }
            self?.answers.give(answer)
        }
        bridge.observe(.endSession) { [weak self] in
            self?.host?.endSession()
        }
        bridge.outgoing = nil
        bridge.observe(.sendText) { [weak self] in
            guard let text = self?.bridge?.takeOutgoing() else { return }
            self?.host?.say(text)
        }
        bridge.observe(.stop) { [weak self] in
            self?.finish(String(localized: "Sharing has ended."))
        }
        running = Task { [weak self] in
            await host.run()
            if host.status.phase == .failed { DispatchQueue.main.async { self?.turnedAway(host) } }
        }
        // a timer of its own queue: it must not hang on the main thread's run loop - without a heartbeat the app takes the connection back after eight seconds
        let heartbeat = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "info.schmoldt.quickdesk.heartbeat", qos: .utility))
        heartbeat.schedule(deadline: .now() + HostStatus.heartbeatEvery, repeating: HostStatus.heartbeatEvery)
        heartbeat.setEventHandler { [weak host] in
            writer.write { host?.status }
        }
        heartbeat.resume()
        self.heartbeat = heartbeat
    }

    override func broadcastFinished() {
        stop()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, let host, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var orientation = CGImagePropertyOrientation.up
        if let value = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
           let read = CGImagePropertyOrientation(rawValue: value.uint32Value) {
            orientation = read
        }
        host.submit(buffer, orientation: orientation)
    }

    private func stop() {
        heartbeat?.cancel()
        heartbeat = nil
        // however it was stopped (in the app or with the red symbol of iOS): nobody is allowed any more - else the app's host, which connects next, would go on with the
        // session. The supporter hears that it is over before the connection closes with `running`
        host?.endSharing()
        running?.cancel()
        running = nil
        answers.cancelAll()
        if let bridge {
            bridge.revoke()
            var status = host?.status ?? HostStatus(phase: .stopped)
            status.phase = .stopped
            status.question = nil
            status.viewer = nil
            if let writer { writer.end(status) } else { bridge.status = status }
            Bridge.post(.status)
        }
        host = nil
    }

    private func finish(_ text: String) {
        stop()
        finishBroadcastWithError(NSError(domain: "info.schmoldt.quickdesk", code: 1, userInfo: [NSLocalizedDescriptionKey: text]))
    }

    /// The server will not have this device any more (it restarted, and the invitation has run out meanwhile): nobody will ever see the picture, so the sharing ends and
    /// iOS says so. The reason is in the app: its own host connects next and gets the same answer.
    private func turnedAway(_ host: QuickDeskHost) {
        guard self.host === host else { return }
        finish(String(localized: "The server has refused the connection. Open QuickDesk to see why."))
    }

    /// The question as a notification, for when the app is not in front: a tap opens QuickDesk, which shows the question itself (the notification has no buttons:
    /// the fixed sentence and the default "Ablehnen" are only in the app).
    static func notify(_ question: DeskQuestion) {
        notify("question-\(question.session)", String(localized: "\(name(of: question)) wants to view your screen. Tap here to answer."))
    }

    /// As the app calls the supporter (ViewerName): "?" is a server that names nobody.
    static func name(of question: DeskQuestion) -> String { name(question.viewer) }
    static func name(_ viewer: String) -> String { viewer.isEmpty || viewer == "?" ? String(localized: "Someone") : viewer }

    /// The notification that the supporter sent a text. QuickDesk takes it away when it comes to the front (AppModel.textCame).
    static let text = "text"

    /// The notification that somebody watches who was not asked for again; it goes with the session.
    static let watching = "watching"

    static func notify(_ identifier: String, _ text: String) {
        let content = UNMutableNotificationContent()
        content.title = "QuickDesk"
        content.body = text
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    static func unnotify(_ identifier: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}
