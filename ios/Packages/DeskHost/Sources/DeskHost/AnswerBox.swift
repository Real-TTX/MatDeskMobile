import Foundation

/// Waits for the person's answer to the question of a session. It is no without an answer within the time, and when the question is taken back (the task that asks is
/// cancelled: the supporter left, the connection broke, the person ended it), when the same session asks anew, and when the box is closed.
public final class AnswerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [String: (ticket: Int, answer: CheckedContinuation<Bool, Never>)] = [:]
    private var tickets = 0

    /// The question of this session is over, whichever way: what else still asks it (its notification) can go. Called on any thread.
    public var over: (@Sendable (String) -> Void)?

    public init() {}

    public func wait(for session: String, timeout: TimeInterval) async -> Bool {
        // every question has its own ticket: the time of an old one does not end a new one of the same session
        let ticket: Int = lock.withLock {
            tickets += 1
            return tickets
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let before = lock.withLock { waiting.updateValue((ticket, continuation), forKey: session) }
                before?.answer.resume(returning: false)
                // taken back before it waited: `onCancel` ran already and found nothing
                if Task.isCancelled { resolve(session, ticket: ticket, false) }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.resolve(session, ticket: ticket, false)
                }
            }
        } onCancel: {
            resolve(session, ticket: ticket, false)
        }
    }

    /// False when nobody waits for this answer any more.
    @discardableResult
    public func give(_ answer: HostAnswer) -> Bool {
        resolve(answer.session, ticket: nil, answer.allow)
    }

    /// Every open question is no.
    public func cancelAll() {
        for session in lock.withLock({ Array(waiting.keys) }) { resolve(session, ticket: nil, false) }
    }

    /// `ticket` nil: whichever question of the session is open.
    @discardableResult
    private func resolve(_ session: String, ticket: Int?, _ allow: Bool) -> Bool {
        let open = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            guard let open = waiting[session], ticket == nil || ticket == open.ticket else { return nil }
            waiting[session] = nil
            return open.answer
        }
        guard let open else { return false }
        open.resume(returning: allow)
        over?(session)
        return true
    }
}
