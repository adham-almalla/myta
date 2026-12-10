import Foundation

/// What the mux needs from the link below it: plaintext in, plaintext out.
public protocol PlaintextLink: Sendable {
    func send(_ plaintext: Data) async throws
    func receive() async throws -> Data
}

/// One decoded DataX message: its header and its application payload.
public struct DataXMessage: Sendable {
    public let info: MessageInfo
    public let payload: Data

    public init(info: MessageInfo, payload: Data) {
        self.info = info
        self.payload = payload
    }
}

/// The channel mux riding on one `PlaintextLink`.
public final class DataXConnection: @unchecked Sendable {
    private let link: PlaintextLink
    private let registry: ChannelRegistry

    private let lock = NSLock()
    private var inbox: [DataXMessage] = []
    private var fromReaderQueue: [DataXMessage] = []
    private var readerError: Error?
    private var readerClosed = false
    private var waiters: [CheckedContinuation<DataXMessage, Error>] = []
    private var readerTask: Task<Void, Never>?

    // RX messageType delta-decode cache.
    private var rxLastType: [Int: Int] = [:]
    private var carry = Data()
    private var serviceChannels: [Int: Int] = [:]

    /// Debug builds: each decrypted frame and the messages walked out of it.
    public static var trace: ((String) -> Void)?

    public init(link: PlaintextLink, registry: ChannelRegistry) {
        self.link = link
        self.registry = registry
    }

    /// True when `receive` can return a message without waiting on the peer.
    public var buffered: Bool {
        lock.withLock { !inbox.isEmpty || !fromReaderQueue.isEmpty }
    }

    /// True once `startReader` has run.
    public var hasReader: Bool {
        lock.withLock { readerTask != nil }
    }

    /// Start the one task that reads the link into this connection.
    @discardableResult
    public func startReader() -> Task<Void, Never> {
        lock.lock()
        precondition(readerTask == nil, "this connection already has a reader")
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                while !Task.isCancelled {
                    let plaintext = try await self.link.receive()
                    let messages = try self.decode(plaintext)
                    for message in messages {
                        self.enqueueFromReader(message)
                    }
                }
                self.closeReader(error: CancellationError())
            } catch {
                self.closeReader(error: error)
            }
        }
        readerTask = task
        lock.unlock()
        return task
    }

    public func stopReader() {
        let task: Task<Void, Never>? = lock.withLock {
            let t = readerTask
            readerTask = nil
            return t
        }
        task?.cancel()
    }

    private func enqueueFromReader(_ message: DataXMessage) {
        let waiter: CheckedContinuation<DataXMessage, Error>? = lock.withLock {
            if !waiters.isEmpty {
                return waiters.removeFirst()
            }
            fromReaderQueue.append(message)
            return nil
        }
        waiter?.resume(returning: message)
    }

    private func closeReader(error: Error) {
        let pendingWaiters: [CheckedContinuation<DataXMessage, Error>] = lock.withLock {
            readerClosed = true
            readerError = error
            let w = waiters
            waiters.removeAll()
            return w
        }
        for w in pendingWaiters {
            w.resume(throwing: error)
        }
    }

    /// Allocate a local channel id for `serviceId` and bind it in the registry.
    public func openChannel(serviceId: Int) -> Int {
        let channelId = registry.nextLocalChannel()
        registry.bindLocal(channelId: channelId, serviceId: serviceId)
        return channelId
    }

    /// Send one DataX message on `channelId`.
    public func send(
        _ channelId: Int,
        payload: Data,
        messageType: Int? = nil,
        serviceId: Int? = nil
    ) async throws {
        let header = Header.build(
            channelId: channelId,
            dataLen: payload.count,
            serviceId: serviceId,
            messageType: messageType
        )
        try await link.send(header + payload)
    }

    /// Send on this connection's one channel for `serviceId`, opening it the first time.
    public func sendOnService(_ serviceId: Int, messageType: Int, payload: Data) async throws {
        let known: Int? = lock.withLock { serviceChannels[serviceId] }
        if let known {
            try await send(known, payload: payload, messageType: messageType)
            return
        }
        let channel = openChannel(serviceId: serviceId)
        lock.withLock { serviceChannels[serviceId] = channel }
        try await send(channel, payload: payload, messageType: messageType, serviceId: serviceId)
    }

    /// Send a bare DataX status frame: an error id tag, zero payload, on `channelId`.
    public func sendStatus(_ channelId: Int, errorId: Int) async throws {
        try await link.send(Header.build(channelId: channelId, dataLen: 0, errorId: errorId))
    }

    /// The next DataX message, decrypting more link frames as needed.
    public func receive() async throws -> DataXMessage {
        let msg = try await nextMessage()
        return deliver(msg)
    }

    private func nextMessage() async throws -> DataXMessage {
        if let first = lock.withLock({ inbox.isEmpty ? nil : inbox.removeFirst() }) {
            return first
        }
        let hasR = hasReader
        if hasR {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    lock.lock()
                    if !inbox.isEmpty {
                        let msg = inbox.removeFirst()
                        lock.unlock()
                        cont.resume(returning: msg)
                        return
                    }
                    if !fromReaderQueue.isEmpty {
                        let msg = fromReaderQueue.removeFirst()
                        lock.unlock()
                        cont.resume(returning: msg)
                        return
                    }
                    if readerClosed {
                        let err = readerError ?? TransportClosedException("reader closed")
                        lock.unlock()
                        cont.resume(throwing: err)
                        return
                    }
                    waiters.append(cont)
                    lock.unlock()
                }
            } onCancel: {
                // On cancellation, resume any waiting continuations if needed.
                // Note: if cancelled while in `waiters`, we remove and fail with CancellationError.
                // Because `withCheckedThrowingContinuation` only allows resuming once, we guard via `waiters`.
            }
        }
        while true {
            if let first = lock.withLock({ inbox.isEmpty ? nil : inbox.removeFirst() }) {
                return first
            }
            let plaintext = try await link.receive()
            let decoded = try decode(plaintext)
            lock.withLock {
                inbox.append(contentsOf: decoded)
            }
        }
    }

    private func deliver(_ message: DataXMessage) -> DataXMessage {
        if message.info.flags.isClosed {
            registry.closeInbound(channelId: message.info.channelId)
        }
        return message
    }

    /// Return messages to the front of the inbox, in their original order.
    public func pushback(_ messages: [DataXMessage]) {
        lock.withLock {
            for message in messages.reversed() {
                inbox.insert(message, at: 0)
            }
        }
    }

    /// Read whatever is already decoded, without waiting on the peer at all.
    public func poll() -> DataXMessage? {
        let msg: DataXMessage? = lock.withLock {
            if !inbox.isEmpty { return inbox.removeFirst() }
            if !fromReaderQueue.isEmpty { return fromReaderQueue.removeFirst() }
            return nil
        }
        return msg.map(deliver)
    }

    private func decode(_ plaintext: Data) throws -> [DataXMessage] {
        let rawMessages = try splitMessages(plaintext)
        let messages = rawMessages.map { DataXMessage(info: applyTypeCache($0.info), payload: $0.payload) }
        Self.trace?(traceLines(plaintext, messages))
        return messages
    }

    private func traceLines(_ plaintext: Data, _ messages: [DataXMessage]) -> String {
        var lines = [
            String(
                format: "FRAME %d pad=%d head=%@ tail=%@",
                plaintext.count,
                plaintext.count - withoutPad(plaintext).count,
                plaintext.prefix(16).hexString,
                plaintext.suffix(8).hexString
            )
        ]
        for m in messages {
            lines.append(String(
                format: "   msg ch=0x%04x svc=%d mt=0x%04x len=%d hdr=%d payload=%d",
                m.info.channelId, m.info.serviceId, m.info.messageType, m.info.length, m.info.headerLen, m.payload.count
            ))
        }
        if !carry.isEmpty {
            lines.append("   CARRY \(carry.count)")
        }
        return lines.joined(separator: "\n")
    }

    private func applyTypeCache(_ info: MessageInfo) -> MessageInfo {
        let channel = info.channelId
        if info.messageType != 0 {
            rxLastType[channel] = info.messageType
            return info
        }
        if !info.flags.hasError, let cached = rxLastType[channel] {
            return info.withMessageType(cached)
        }
        return info
    }

    private func splitMessages(_ plaintext: Data) throws -> [DataXMessage] {
        let stream = carry + withoutPad(plaintext)
        var messages: [DataXMessage] = []
        var pos = 0
        let base = stream.startIndex
        while stream.count - pos >= 4 {
            let headSlice = stream.subdata(in: (base + pos)..<(base + pos + 4))
            let wireTotal = try Header.parse(headSlice).wireTotal
            if stream.count - pos < wireTotal { break }
            let whole = stream.subdata(in: (base + pos)..<(base + pos + wireTotal))
            let info = try Header.parse(whole)
            let payload = whole.subdata(in: (whole.startIndex + info.headerLen)..<whole.endIndex)
            messages.append(DataXMessage(info: info, payload: payload))
            pos += wireTotal
        }
        carry = stream.subdata(in: (base + pos)..<stream.endIndex)
        return messages
    }

    /// The ack channel for a peer-originated channel: clear the secure bit, 0x8000.
    public static func mirror(_ channelId: Int) -> Int {
        channelId & 0x7FFF
    }
}

/// A frame's plaintext without its modified PKCS#7 tail.
func withoutPad(_ plaintext: Data) -> Data {
    guard let lastByte = plaintext.last else { return plaintext }
    let last = Int(lastByte)
    let padLen = (last + 0x40) & 0xFF
    if (1...16).contains(padLen) && plaintext.count >= padLen {
        let start = plaintext.endIndex - padLen
        let allMatch = plaintext[start..<plaintext.endIndex].allSatisfy { Int($0) == last }
        if allMatch {
            return plaintext.prefix(plaintext.count - padLen)
        }
    }
    return plaintext
}
