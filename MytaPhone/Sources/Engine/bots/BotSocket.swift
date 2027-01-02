import Foundation

/// One WebSocket. `opened`, `heard` and `ended` come one at a time, in order; `ended` comes once, with the HTTP status when
/// the other side refused the upgrade.
final class BotSocket: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let queue = OperationQueue()
    private var session: URLSession!
    private var task: URLSessionWebSocketTask!
    private let lock = NSLock()
    private var over = false
    private let opened: (BotSocket) -> Void
    private let heard: (BotSocket, URLSessionWebSocketTask.Message) -> Void
    private let ended: (Error, Int?) -> Void

    init(_ url: String, headers: [String: String] = [:], opened: @escaping (BotSocket) -> Void = { _ in },
         heard: @escaping (BotSocket, URLSessionWebSocketTask.Message) -> Void, ended: @escaping (Error, Int?) -> Void) throws {
        self.opened = opened; self.heard = heard; self.ended = ended
        super.init()
        guard let u = URL(string: url), ["ws", "wss"].contains(u.scheme ?? "") else { throw BotError(.unreachable, "not a socket address") }
        queue.maxConcurrentOperationCount = 1
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        session = URLSession(configuration: c, delegate: self, delegateQueue: queue)
        var r = URLRequest(url: u, timeoutInterval: 20)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        task = session.webSocketTask(with: r)
        task.maximumMessageSize = 8 << 20
    }

    func start() { task.resume(); listen() }

    private func listen() {
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.addOperation {
                switch result {
                case .success(let m): self.heard(self, m); self.listen()
                case .failure(let e): self.end(e)
                }
            }
        }
    }

    /// Messages go out in the order they are given.
    func send(_ m: URLSessionWebSocketTask.Message) {
        task.send(m) { [weak self] e in if let e { self?.queue.addOperation { self?.end(e) } } }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        end(BotError(.unreachable, "closed"))
    }

    private func end(_ e: Error) {
        let first = lock.withLock { () -> Bool in defer { over = true }; return !over }
        guard first else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let why = BotHTTP.lost(e)
        ended(why is BotError ? why : BotError(.unreachable, "the connection ended"), status.flatMap { $0 >= 400 ? $0 : nil })
        session.invalidateAndCancel()
    }

    func urlSession(_ s: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol p: String?) { opened(self) }
    func urlSession(_ s: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        end(BotError(.unreachable, "closed with \(code.rawValue)"))
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { end(error ?? BotError(.unreachable, "closed")) }
}

/// An answer somebody waits for. The first result counts.
final class Promise<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?
    private var waiting: [UUID: CheckedContinuation<T, Error>] = [:]

    func finish(_ r: Result<T, Error>) {
        let all = lock.withLock { () -> [CheckedContinuation<T, Error>] in
            guard result == nil else { return [] }
            result = r
            defer { waiting = [:] }
            return Array(waiting.values)
        }
        all.forEach { $0.resume(with: r) }
    }

    func value() async throws -> T {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { k in
                let now = lock.withLock { () -> Result<T, Error>? in
                    if let result { return result }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    waiting[id] = k
                    return nil
                }
                if let now { k.resume(with: now) }
            }
        } onCancel: {
            lock.withLock { waiting.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }

    /// The result, or nil when it takes longer than `seconds`.
    func value(within seconds: Double) async throws -> T? {
        try await withThrowingTaskGroup(of: T?.self) { g in
            g.addTask { try await self.value() }
            g.addTask { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); return nil }
            defer { g.cancelAll() }
            return try await g.next() ?? nil
        }
    }
}

/// One at a time, in the order they came.
actor Turnstile {
    private var busy = false
    private var line: [CheckedContinuation<Void, Never>] = []
    private func enter() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { line.append($0) }
    }
    private func leave() { if line.isEmpty { busy = false } else { line.removeFirst().resume() } }
    nonisolated func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        await enter()
        do { let r = try await work(); await leave(); return r } catch { await leave(); throw error }
    }
}
