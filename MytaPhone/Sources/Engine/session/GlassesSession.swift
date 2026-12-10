import Foundation

/// Work for the session to do on the link. Runs on the session's own task.
public typealias SessionCommand = @Sendable (GlassesSession) async throws -> Void

/// Runs for every message of one service, before the message is published.
public protocol Responder: AnyObject, Sendable {
    func respond(message: DataXMessage, connection: DataXConnection) async throws
}

/// The bounded wait this session owns ran out.
public struct LinkTimeoutException: Error, CustomStringConvertible, Sendable {
    public let what: String
    public let cause: Error?
    public var description: String { what }

    public init(_ what: String, cause: Error? = nil) {
        self.what = what
        self.cause = cause
    }
}

/// The one object that owns the link.
public final class GlassesSession: @unchecked Sendable {
    private let transport: Transport
    private let trust: TrustExchange?
    private let linkSetupReadTimeoutMillis: Int64
    private let linkFactory: @Sendable (Transport) -> SecureLink

    private let lock = NSLock()
    private var responders: [Int: Responder] = [:]
    private var stopped = false
    private var supervisorTask: Task<Void, Never>?
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []
    private var commandContinuation: AsyncStream<SessionCommand>.Continuation?
    private let commandStream: AsyncStream<SessionCommand>

    private var eventContinuation: AsyncStream<SessionEvent>.Continuation?
    public let events: AsyncStream<SessionEvent>

    private var secureLink: SecureLink?
    private var registry = ChannelRegistry()

    public private(set) var connection: DataXConnection?
    public private(set) var trustResult: TrustResult?

    public static let LINK_SETUP_CHANNEL = 0x8001
    public static let END_LINK_SETUP_TIMEOUT_MILLIS: Int64 = 5_000
    public static let CHANNEL_SETTLE_MILLIS: Int64 = 0
    public static let LINK_SETUP_READ_TIMEOUT_MILLIS: Int64 = 10_000

    private static let BACKOFF_MILLIS: [Int64] = [1_000, 2_000, 4_000, 8_000]
    private static let SUCCESS = 0x1000
    private static let SERVICE_NOT_FOUND = 0xC001
    private static let REFUSED_PEER_SERVICES: Set<Int> = [30, 79]

    public init(
        transport: Transport,
        trust: TrustExchange? = nil,
        settleMillis: Int64 = CHANNEL_SETTLE_MILLIS,
        linkSetupReadTimeoutMillis: Int64 = LINK_SETUP_READ_TIMEOUT_MILLIS,
        linkFactory: @escaping @Sendable (Transport) -> SecureLink = { SecureLink(transport: $0) }
    ) {
        precondition(settleMillis == 0, "a positive channel settle cannot be implemented; measured value is 0")
        self.transport = transport
        self.trust = trust
        self.linkSetupReadTimeoutMillis = linkSetupReadTimeoutMillis
        self.linkFactory = linkFactory

        var evCont: AsyncStream<SessionEvent>.Continuation!
        self.events = AsyncStream { evCont = $0 }
        self.eventContinuation = evCont

        var cmdCont: AsyncStream<SessionCommand>.Continuation!
        self.commandStream = AsyncStream { cmdCont = $0 }
        self.commandContinuation = cmdCont
    }

    private static let nullTrust: TrustExchange? = nil

    /// Start connecting. Returns at once; the work happens on a background Task.
    public func start() {
        lock.withLock {
            guard supervisorTask == nil else { return }
            supervisorTask = Task { [weak self] in
                await self?.supervise()
            }
        }
    }

    /// Ask the session to finish, and wait until it lets go of the socket.
    public func stop() async {
        let task: Task<Void, Never>? = lock.withLock {
            stopped = true
            let w = stopWaiters
            stopWaiters.removeAll()
            w.forEach { $0.resume() }
            return supervisorTask
        }
        commandContinuation?.finish()
        transport.close()
        await task?.value
        lock.withLock { supervisorTask = nil }
        eventContinuation?.finish()
    }

    /// Queue work for the session's task.
    public func submit(_ command: @escaping SessionCommand) {
        commandContinuation?.yield(command)
    }

    /// Run `responder` for every message of `serviceId`, before the message is published.
    public func addResponder(serviceId: Int, responder: Responder) {
        lock.withLock { responders[serviceId] = responder }
    }

    public func removeResponder(serviceId: Int) {
        lock.withLock { responders.removeValue(forKey: serviceId) }
    }

    private func publish(_ event: SessionEvent) {
        eventContinuation?.yield(event)
    }

    private var isStopped: Bool {
        lock.withLock { stopped }
    }

    /// Connect, then keep reconnecting with backoff until `stop()`.
    private func supervise() async {
        var attempt = 0
        while true {
            if await runOnce() { attempt = 0 }
            if isStopped { return }
            let waitMs = Self.BACKOFF_MILLIS[min(attempt, Self.BACKOFF_MILLIS.count - 1)]
            await waitStopOrDelay(millis: waitMs)
            if isStopped { return }
            attempt += 1
        }
    }

    private func waitStopOrDelay(millis: Int64) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(millis) * 1_000_000)
                _ = self
            }
            group.addTask { [weak self] in
                guard let self else { return }
                await withCheckedContinuation { cont in
                    self.lock.withLock {
                        if self.stopped {
                            cont.resume()
                        } else {
                            self.stopWaiters.append(cont)
                        }
                    }
                }
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// One connection attempt.
    private func runOnce() async -> Bool {
        var reachedReady = false
        lock.withLock { trustResult = nil }
        publish(LinkStateChanged(state: .connecting))
        do {
            try await transport.connect()
            publish(LinkStateChanged(state: .linkSetup))

            let link = linkFactory(WireTap(transport: transport, publish: publish))
            lock.withLock { secureLink = link }
            try await withLinkDeadline(
                millis: linkSetupReadTimeoutMillis,
                what: "the glasses stopped answering during link setup"
            ) {
                try await link.open()
            }

            let reg = ChannelRegistry()
            let mux = DataXConnection(link: link, registry: reg)
            lock.withLock {
                self.registry = reg
                self.connection = mux
            }

            let reader = mux.startReader()
            defer { reader.cancel() }

            if let exchange = trust {
                publish(LinkStateChanged(state: .trust))
                guard let binding = link.binding else {
                    throw HandshakeException("missing handshake binding")
                }
                let result = try await exchange.run(connection: mux, binding: binding)
                lock.withLock { trustResult = result }
                if !result.complete {
                    publish(ProtocolError(detail: trustFault(result)))
                }
            }

            try await link.finishLinkSetup()
            try await answerTheirEndLinkSetup(mux)
            await settleChannels(mux)

            publish(LinkStateChanged(state: .ready))
            reachedReady = true
            await pump()
            publish(LinkStateChanged(state: .disconnected))
        } catch is CancellationError {
            publish(LinkStateChanged(state: .disconnected))
        } catch {
            if isStopped {
                publish(LinkStateChanged(state: .disconnected))
            } else {
                let r = reason(error)
                publish(ProtocolError(detail: r))
                if let connErr = error as? TransportConnectException {
                    publish(ConnectFailed(failure: connErr.failure))
                }
                publish(LinkStateChanged(state: .lost, reason: r))
            }
        }
        lock.withLock {
            secureLink = nil
            connection = nil
        }
        transport.close()
        return reachedReady
    }

    /// Wait for the glasses' own EndLinkSetup, then acknowledge it on the mirror.
    private func answerTheirEndLinkSetup(_ mux: DataXConnection) async throws {
        try await withLinkDeadline(
            millis: Self.END_LINK_SETUP_TIMEOUT_MILLIS,
            what: "the glasses did not send their EndLinkSetup"
        ) {
            while true {
                let message = try await mux.receive()
                if message.info.channelId == Self.LINK_SETUP_CHANNEL &&
                    message.info.messageType == LinkSetupMsgType.endLinkSetup.rawValue {
                    try await mux.sendStatus(DataXConnection.mirror(message.info.channelId), errorId: Self.SUCCESS)
                    return
                }
                await self.handleMessage(message)
            }
        }
    }

    /// Drain what the glasses said during link setup before anyone allocates a local channel.
    private func settleChannels(_ mux: DataXConnection) async {
        while !isStopped {
            guard let message = mux.poll() else { break }
            await handleMessage(message)
        }
    }

    /// Read the link until `stop()`, with commands going out beside the reads.
    private func pump() async {
        let commandsTask = Task { [weak self] in
            guard let self else { return }
            for await command in self.commandStream {
                if Task.isCancelled || self.isStopped { break }
                try? await command(self)
            }
        }
        defer { commandsTask.cancel() }

        while !Task.isCancelled && !isStopped {
            guard let mux = lock.withLock({ connection }) else { break }
            do {
                let message = try await mux.receive()
                await handleMessage(message)
            } catch {
                break
            }
        }
    }

    private func handleMessage(_ message: DataXMessage) async {
        let info = message.info
        guard let mux = lock.withLock({ connection }) else { return }

        if info.serviceId != 0 {
            registry.bindInbound(channelId: info.channelId, serviceId: info.serviceId)
        }
        let serviceId = registry.serviceForInbound(channelId: info.channelId)

        if Self.REFUSED_PEER_SERVICES.contains(serviceId) &&
            (info.channelId & 0x8000) != 0 &&
            !info.flags.hasError {
            try? await mux.sendStatus(DataXConnection.mirror(info.channelId), errorId: Self.SERVICE_NOT_FOUND)
        }

        let responder = lock.withLock { responders[serviceId] }
        if let responder, !info.flags.hasError {
            do {
                try await responder.respond(message: message, connection: mux)
            } catch is CancellationError {
                return
            } catch {
                publish(ProtocolError(
                    detail: "responder for service \(serviceId) failed: \(error)",
                    frame: message.payload
                ))
            }
        }

        if info.flags.hasError {
            if info.errorId != Self.SUCCESS {
                publish(ProtocolError(detail: String(
                    format: "service %d answered status 0x%04x on channel 0x%04x",
                    serviceId, info.errorId, info.channelId
                )))
            }
            return
        }

        if info.flags.isClosed && message.payload.isEmpty { return }
        publish(ServiceData(serviceId: serviceId, messageType: info.messageType, payload: message.payload))
    }

    /// Run `body` with a bound on how long it may wait for the peer.
    private func withLinkDeadline<T>(
        millis: Int64,
        what: String,
        body: () async throws -> T
    ) async throws -> T {
        let settled = AtomicFlag()
        let watchdog = Task { [transport] in
            try? await Task.sleep(nanoseconds: UInt64(millis) * 1_000_000)
            if !Task.isCancelled && settled.claim() {
                transport.close()
            }
        }
        defer { watchdog.cancel() }
        do {
            let result = try await body()
            _ = settled.claim()
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if !settled.claim() {
                throw LinkTimeoutException(what, cause: error)
            }
            throw error
        }
    }

    private func reason(_ error: Error) -> String {
        let detail = "\(error)"
        if lock.withLock({ secureLink?.lastCommand }) == StreamCommand.lost.rawValue {
            return "\(detail) (the glasses signalled stream 0 LOST)"
        }
        return detail
    }

    private func trustFault(_ result: TrustResult) -> String {
        let status = result.refusal.map { String(format: " (status 0x%04x)", $0) } ?? ""
        var faults: [String] = []
        if !result.txOk { faults.append("the glasses did not accept our credential\(status)") }
        if !result.rxOk { faults.append("the glasses sent no credential of their own") }
        return "trust incomplete: \(faults.joined(separator: " and ")) (txOk=\(result.txOk) rxOk=\(result.rxOk))"
    }

    private final class WireTap: Transport {
        private let transport: Transport
        private let publish: @Sendable (SessionEvent) -> Void

        init(transport: Transport, publish: @escaping @Sendable (SessionEvent) -> Void) {
            self.transport = transport
            self.publish = publish
        }

        func connect() async throws { try await transport.connect() }

        func send(_ frame: Data) async throws {
            publish(WireFrame(outbound: true, data: frame))
            try await transport.send(frame)
        }

        func receive() async throws -> Data {
            let frame = try await transport.receive()
            publish(WireFrame(outbound: false, data: frame))
            return frame
        }

        func close() { transport.close() }
    }
}

private final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}
