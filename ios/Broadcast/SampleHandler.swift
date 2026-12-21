import DeskHost
import ReplayKit
import UserNotifications

/// The broadcast extension: while the person shares the screen ("Bildschirmaufnahme" › QuickDesk), it is the desk host. It reads what the app prepared (Bridge.config),
/// connects, and asks every question through the app - the extension has no window: the app shows the question (when it is in front, at once; else a notification
/// brings it there). Without an answer within the time it is no - unless the person allowed this viewer in the app just before sharing (Bridge.approval). The picture
/// leaves the phone only for an accepted session. Its attach takes the connection over from the app's host.
final class SampleHandler: RPBroadcastSampleHandler {
    private var host: QuickDeskHost?
    private var running: Task<Void, Never>?
    private var heartbeat: DispatchSourceTimer?
    private let bridge = Bridge()
    private let answers = AnswerBox()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard let bridge, let config = bridge.config else {
            finish("Öffnen Sie zuerst QuickDesk und starten Sie die Freigabe dort.")
            return
        }
        bridge.answer = nil
        let answers = self.answers
        let host = QuickDeskHost(config: config, role: .broadcast) { question in
            // allowed in the app a moment ago (before the screen was shared): the same viewer connecting again is not asked twice
            if Bridge()?.approval?.approves(question) == true { return true }
            SampleHandler.notify(question)
            return await answers.wait(for: question.session, timeout: DeskHandshake.answerTime)
        }
        host.changed = { status in
            bridge.status = status
            Bridge.post(.status)
        }
        self.host = host
        bridge.status = host.status
        Bridge.post(.status)

        bridge.observe(.answer) { [weak self] in
            guard let answer = self?.bridge?.answer else { return }
            self?.answers.give(answer)
        }
        bridge.observe(.endSession) { [weak self] in
            guard let host = self?.host else { return }
            Task { await host.endSession() }
        }
        bridge.observe(.stop) { [weak self] in
            self?.finish("Die Freigabe ist beendet.")
        }
        bridge.observe(.renewPassword) { [weak self] in
            self?.host?.renewPassword()
        }
        running = Task { await host.run() }
        // a timer of its own queue: it must not hang on the main thread's run loop - without a heartbeat the app takes the connection back after eight seconds
        let heartbeat = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "info.schmoldt.quickdesk.heartbeat", qos: .utility))
        heartbeat.schedule(deadline: .now() + HostStatus.heartbeatEvery, repeating: HostStatus.heartbeatEvery)
        heartbeat.setEventHandler { [weak host] in
            guard let host else { return }
            bridge.status = host.status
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
        running?.cancel()
        running = nil
        answers.cancelAll()
        if let bridge {
            var status = host?.status ?? HostStatus(phase: .stopped)
            status.phase = .stopped
            status.question = nil
            status.viewer = nil
            bridge.status = status
            Bridge.post(.status)
        }
        host = nil
    }

    private func finish(_ text: String) {
        stop()
        finishBroadcastWithError(NSError(domain: "info.schmoldt.quickdesk", code: 1, userInfo: [NSLocalizedDescriptionKey: text]))
    }

    /// The question as a notification, for when the app is not in front: a tap opens QuickDesk, which shows the question itself (the notification has no buttons:
    /// the fixed sentence and the default "Ablehnen" are only in the app).
    static func notify(_ question: DeskQuestion) {
        let content = UNMutableNotificationContent()
        content.title = "QuickDesk"
        content.body = "\(question.viewer) möchte Ihren Bildschirm ansehen. Tippen Sie hier, um zu antworten."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "question-\(question.session)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

/// Waits for the person's answer to one session's question; no answer within the time, or the broadcast ending, is no.
final class AnswerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [String: CheckedContinuation<Bool, Never>] = [:]

    func wait(for session: String, timeout: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            lock.withLock { waiting[session] = continuation }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.resolve(session, false)
            }
        }
    }

    func give(_ answer: HostAnswer) {
        resolve(answer.session, answer.allow)
    }

    func cancelAll() {
        let all = lock.withLock { () -> [CheckedContinuation<Bool, Never>] in
            let list = Array(waiting.values)
            waiting.removeAll()
            return list
        }
        all.forEach { $0.resume(returning: false) }
    }

    private func resolve(_ session: String, _ allow: Bool) {
        let continuation = lock.withLock { waiting.removeValue(forKey: session) }
        continuation?.resume(returning: allow)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["question-\(session)"])
    }
}
