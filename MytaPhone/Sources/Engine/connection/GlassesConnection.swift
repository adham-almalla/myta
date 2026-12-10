import Foundation

/// Multi-subscriber broadcast helper for `AsyncStream`.
public final class Broadcast<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Element>.Continuation] = [:]

    public init() {}

    public func send(_ value: Element) {
        let list = lock.withLock { Array(continuations.values) }
        for c in list { c.yield(value) }
    }

    public func stream() -> AsyncStream<Element> {
        let id = UUID()
        return AsyncStream { cont in
            self.lock.withLock { self.continuations[id] = cont }
            cont.onTermination = { [weak self] _ in
                self?.lock.withLock { _ = self?.continuations.removeValue(forKey: id) }
            }
        }
    }
}

/// Multi-subscriber state holder, analogous to Kotlin's `MutableStateFlow`.
public final class StateBox<Value: Sendable & Equatable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    private var continuations: [UUID: AsyncStream<Value>.Continuation] = [:]

    public init(_ initial: Value) {
        self._value = initial
    }

    public var value: Value {
        get { lock.withLock { _value } }
        set {
            let list: [AsyncStream<Value>.Continuation] = lock.withLock {
                if _value == newValue { return [] }
                _value = newValue
                return Array(continuations.values)
            }
            for c in list { c.yield(newValue) }
        }
    }

    public func stream() -> AsyncStream<Value> {
        let id = UUID()
        return AsyncStream { cont in
            let current = self.lock.withLock {
                self.continuations[id] = cont
                return self._value
            }
            cont.yield(current)
            cont.onTermination = { [weak self] _ in
                self?.lock.withLock { _ = self?.continuations.removeValue(forKey: id) }
            }
        }
    }
}

/// The one object that decides which glasses, holds one session, and publishes one state.
public final class GlassesConnection: @unchecked Sendable {
    private let store: IdentityStore
    private let hosts: SessionHostFactory

    public let stateBox = StateBox(GlassesState())
    public var state: GlassesState { stateBox.value }
    public func stateStream() -> AsyncStream<GlassesState> { stateBox.stream() }

    private let serviceDataBroadcast = Broadcast<ServiceData>()
    public func serviceDataStream() -> AsyncStream<ServiceData> { serviceDataBroadcast.stream() }

    private let warningsBroadcast = Broadcast<String>()
    public func warningsStream() -> AsyncStream<String> { warningsBroadcast.stream() }

    private let lock = NSLock()
    private var job: Task<Void, Never>?
    private var _running = false
    private var host: SessionHost?
    private var lastOverride: GlassesTarget?

    private var canaryAnswered = false
    private var judged = false
    private var deadline: Task<Void, Never>?
    private var statusChannel: Int?

    public static let CANARY_TIMEOUT_MILLIS: Int64 = 20_000
    private static let SVC_AIRSHIP = 20
    private static let SVC_MEDIA_STREAMING_CONTROL = 51350

    public var running: Bool { lock.withLock { _running } }

    public init(store: IdentityStore, hosts: SessionHostFactory) {
        self.store = store
        self.hosts = hosts
    }

    /// Choose a target, open a session on it, and keep the state current until `stop()`.
    public func start(override: GlassesTarget? = nil) {
        lock.withLock {
            lastOverride = override
            _running = true
            job?.cancel()
            job = Task { [weak self] in
                await self?.runStart(override: override)
            }
        }
    }

    private func runStart(override: GlassesTarget?) async {
        do {
            let bundles = try store.all()
            let bundle: IdentityBundle? = if let override {
                bundles.first { $0.serial == override.serial }
            } else {
                try store.load()
            }
            let target: GlassesTarget? = override ?? bundle.map {
                GlassesTarget(link: .bluetooth(address: $0.glassesAddress), serial: $0.serial)
            }
            guard let target else {
                stateBox.value = GlassesState(reason: idleReason(bundles))
                return
            }

            stateBox.value = GlassesState(target: target)
            let opened = hosts.create(target: target, bundle: bundle)
            lock.withLock { host = opened }
            opened.start()
            for await event in opened.events {
                if Task.isCancelled { break }
                await onEvent(event, host: opened, bundle: bundle)
            }
        } catch {
            warningsBroadcast.send("connection start failed: \(error)")
        }
    }

    /// Let go of the link without ending the connection, so another session can have the glasses.
    public func pause(why: String) async {
        let (h, j) = lock.withLock {
            let h = host
            let j = job
            host = nil
            job = nil
            return (h, j)
        }
        await h?.stop()
        j?.cancel()
        await j?.value
        var s = stateBox.value
        s.link = .disconnected
        s.reason = why
        stateBox.value = s
    }

    /// Reconnect after `pause`, unless `stop()` ran in between.
    public func resume() {
        let shouldResume = lock.withLock { _running && job == nil }
        if shouldResume {
            let over = lock.withLock { lastOverride }
            start(override: over)
        }
    }

    /// Ask svc28 again on the session's own status channel.
    public func refreshDeviceState() {
        guard let channel = lock.withLock({ statusChannel }) else { return }
        submit { conn in
            _ = try await subscribeOn(conn, channel: channel)
        }
    }

    /// Run `work` on the live session with its mux. Dropped when nothing is connected.
    public func submit(_ work: @escaping @Sendable (DataXConnection) async throws -> Void) {
        let h = lock.withLock { host }
        h?.submit(work)
    }

    /// Finish, and do not return until the session has let go of the socket AND the event collector has stopped.
    public func stop() async {
        let (h, j) = lock.withLock {
            _running = false
            let h = host
            let j = job
            host = nil
            job = nil
            return (h, j)
        }
        await h?.stop()
        j?.cancel()
        await j?.value
    }

    private func onEvent(_ event: SessionEvent, host: SessionHost, bundle: IdentityBundle?) async {
        switch event {
        case let e as LinkStateChanged:
            let fresh = e.state == .connecting
            if fresh { newAttempt() }
            let refused = e.state == .ready && !host.trustComplete && host.credentialReceived
            var s = stateBox.value
            s.link = refused ? .lost : e.state
            s.reason = fresh ? "" : e.reason
            if fresh { s.failure = nil }
            if refused {
                s.diagnosis = .evicted
            } else if e.state == .ready {
                s.diagnosis = nil
            }
            stateBox.value = s

            if refused {
                await judge(host: host, bundle: bundle)
            } else if e.state == .ready {
                await onReady(host: host, bundle: bundle)
            } else if e.state == .lost || e.state == .disconnected {
                await judge(host: host, bundle: bundle)
            }

        case let e as ConnectFailed:
            var s = stateBox.value
            s.failure = e.failure
            stateBox.value = s

        case let e as ServiceData:
            if e.serviceId == SVC_PEER_BUILD_INFO && e.messageType == MT_PEER_DEVICE_INFO {
                lock.withLock { canaryAnswered = true }
                decodeInto(e) { st, ev in
                    var next = st
                    next.info = try decodePeerDeviceInfo(ev.payload)
                    return next
                }
                await judge(host: host, bundle: bundle)
            }
            if e.serviceId == SVC_STATUS && isDeviceStateType(e.messageType) {
                decodeInto(e) { st, ev in
                    let update = try decodeDeviceStateUpdate(messageType: ev.messageType, payload: ev.payload)
                    var next = st
                    next.device = mergeDeviceState(st.device ?? DeviceState(), update.state)
                    return next
                }
            }
            if e.serviceId != Self.SVC_AIRSHIP && e.serviceId != Self.SVC_MEDIA_STREAMING_CONTROL {
                serviceDataBroadcast.send(e)
            }

        case let e as ProtocolError:
            warningsBroadcast.send(e.detail)

        default:
            break
        }
    }

    private func decodeInto(_ event: ServiceData, apply: (GlassesState, ServiceData) throws -> GlassesState) {
        do {
            stateBox.value = try apply(stateBox.value, event)
        } catch {
            warningsBroadcast.send("could not decode \(event): \(error)")
        }
    }

    private func newAttempt() {
        let dl = lock.withLock { () -> Task<Void, Never>? in
            canaryAnswered = false
            judged = false
            let d = deadline
            deadline = nil
            return d
        }
        dl?.cancel()
        var s = stateBox.value
        s.diagnosis = s.diagnosis == .evicted ? .evicted : nil
        s.device = nil
        s.info = nil
        stateBox.value = s
    }

    private func onReady(host: SessionHost, bundle: IdentityBundle?) async {
        host.submit { [weak self] conn in
            try await announcePeerAppInfo(conn)
            let ch = try await subscribeOn(conn, channel: nil)
            self?.lock.withLock { self?.statusChannel = ch }
            try await syncClock(conn)
        }
        if lock.withLock({ canaryAnswered }) {
            await judge(host: host, bundle: bundle)
            return
        }
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.CANARY_TIMEOUT_MILLIS) * 1_000_000)
            guard let self, !Task.isCancelled else { return }
            self.lock.withLock { self.deadline = nil }
            await self.judge(host: host, bundle: bundle)
        }
        lock.withLock { deadline = task }
    }

    private func judge(host: SessionHost, bundle: IdentityBundle?) async {
        let (shouldRun, dl, answered) = lock.withLock { () -> (Bool, Task<Void, Never>?, Bool) in
            if judged { return (false, nil, false) }
            judged = true
            let d = deadline
            deadline = nil
            return (true, d, canaryAnswered)
        }
        guard shouldRun else { return }
        dl?.cancel()

        let trustOk = host.trustComplete
        let theirs = host.credentialReceived
        guard let bundle else {
            var s = stateBox.value
            s.diagnosis = diagnose(trustOk: trustOk, canaryAnswered: answered, credentialReceived: theirs)
            stateBox.value = s
            return
        }
        let checked = try? await verifyBundle(bundle) {
            Probe(trustOk: trustOk, answered: answered, theirs: theirs)
        }
        if let checked {
            if let stored = try? store.load(serial: bundle.serial), stored.state != checked.bundle.state {
                try? store.save(stored.withState(checked.bundle.state))
            }
            var s = stateBox.value
            s.diagnosis = checked.diagnosis
            stateBox.value = s
        }
    }

    private struct Probe: SessionProbe {
        let trustOk: Bool
        let answered: Bool
        let theirs: Bool
        func runTrust() async -> Bool { trustOk }
        func readCanary() async -> Bool { answered }
        func credentialReceived() async -> Bool { theirs }
    }

    private func idleReason(_ bundles: [IdentityBundle]) -> String {
        if bundles.isEmpty {
            return "No glasses are set up on this phone yet. Set up glasses to start."
        }
        return "More than one pair of glasses is set up on this phone. Choose which one to use."
    }
}
