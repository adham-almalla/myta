import Foundation

/// Every SDU in both directions, so a session that misbehaves can be diffed against one that did not.
public protocol WireLog: Sendable {
    /// `outbound` is true for a frame the phone sent.
    func trace(outbound: Boolean, frame: Data)
}

public typealias Boolean = Bool

/// A `WireLog` that appends `direction timestamp length hex` to a file, one line per SDU.
public final class FileWireLog: WireLog, @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private var flushedAt: TimeInterval = 0

    public init(fileURL: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil)
        } else {
            let size = (try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
            if size >= (64 << 20) {
                try Data().write(to: fileURL)
            }
        }
        self.handle = try FileHandle(forWritingTo: fileURL)
        try self.handle.seekToEnd()
    }

    public func trace(outbound: Bool, frame: Data) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let sec = nowMs / 1000
        let ms = String(format: "%03d", abs(nowMs % 1000))
        let line = "\(outbound ? "tx" : "rx") \(sec).\(ms) \(frame.count) \(frame.hexString)\n"
        if let data = line.data(using: .utf8) {
            lock.withLock {
                try? handle.write(contentsOf: data)
            }
        }
    }

    public func close() {
        lock.withLock {
            try? handle.close()
        }
    }
}

extension Data {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
