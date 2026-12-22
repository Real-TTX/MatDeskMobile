import Foundation

/// Writes the state of the broadcast for the app (Bridge.status). Two threads do that: the host whenever something changes, and the heartbeat every two seconds. One waits
/// for the other, and each writes what is so at that moment - else a heartbeat that had read just before put its older state over "Anna watches", and for some seconds the
/// page said that nobody does. After the end nothing is written any more.
public final class StatusWriter: @unchecked Sendable {
    private let bridge: Bridge
    private let lock = NSLock()
    private var isOver = false

    public init(_ bridge: Bridge) { self.bridge = bridge }

    /// `now` reads the state; nil when its host is gone.
    public func write(_ now: () -> HostStatus?) {
        lock.withLock {
            guard !isOver, let status = now() else { return }
            bridge.status = status
        }
    }

    public func end(_ status: HostStatus) {
        lock.withLock {
            isOver = true
            bridge.status = status
        }
    }
}
