import Foundation

/// Counts what a link receives, cheaply enough to sit on the read path of a video stream.
public final class LinkMeter: WireLog, @unchecked Sendable {
    private let lock = NSLock()
    private var _lastRxAt: Int64 = 0
    private var _rxBytes: Int64 = 0

    public init() {}

    public var lastRxAt: Int64 { lock.withLock { _lastRxAt } }
    public var rxBytes: Int64 { lock.withLock { _rxBytes } }

    public func trace(outbound: Bool, frame: Data) {
        if outbound { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        lock.withLock {
            _lastRxAt = now
            _rxBytes += Int64(frame.count)
        }
    }
}
