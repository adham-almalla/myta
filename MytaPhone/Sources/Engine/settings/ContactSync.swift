import Foundation

/// Keeps the glasses' contacts_native the same as the phone's address book, as the Meta app does: each pass
/// reads what the glasses hold and hands them up to `batch` changed or removed contacts, until nothing differs.
public final class ContactSync: @unchecked Sendable {
    private let drive: RlDriveResponder
    private let send: @Sendable (Data) async throws -> Void
    private let gate = AsyncMutex()
    var batch = 100
    var timeoutSeconds: Double = 8

    /// `send` puts one RLDrive message (svc33, type 1) on the glasses' link.
    public init(drive: RlDriveResponder, send: @escaping @Sendable (Data) async throws -> Void) {
        self.drive = drive
        self.send = send
    }

    public struct Outcome: Sendable, Equatable {
        public var held = 0
        public var sent = 0
        public var removed = 0
        public var answered = true
    }

    /// Brings the glasses to `mine`. One sync at a time.
    public func sync(_ mine: [GlassesContact]) async -> Outcome {
        await gate.withLock { await self.run(mine) }
    }

    private func run(_ mine: [GlassesContact]) async -> Outcome {
        let wanted = Dictionary(mine.map { ($0.id, encodeContact($0)) }, uniquingKeysWith: { a, _ in a })
        var total = Outcome()
        for pass in 0..<50 {
            guard let step = await onePass(wanted) else { total.answered = false; return total }
            if pass == 0 { total.held = step.held }
            total.sent += step.sent
            total.removed += step.removed
            if step.sent + step.removed == 0 { break }
        }
        return total
    }

    private final class Pass: @unchecked Sendable {
        let lock = NSLock()
        var outcome = Outcome()
        var done: CheckedContinuation<Bool, Never>?
        var finished = false
        func finish(_ ok: Bool) {
            let c: CheckedContinuation<Bool, Never>? = lock.withLock {
                if finished { return nil }
                finished = true
                defer { done = nil }
                return done
            }
            c?.resume(returning: ok)
        }
    }

    private func onePass(_ wanted: [String: Data]) async -> Outcome? {
        let id = UUID().uuidString
        let pass = Pass()
        let batch = self.batch
        drive.route(id) { [send] reply, _ in
            if reply.round == 1 {
                var held: [String: Data] = [:]
                for o in reply.objects where o.type == TYPE_CONTACT {
                    if o.deleted { held.removeValue(forKey: o.uri) } else { held[o.uri] = o.bytes }
                }
                let changed = wanted.keys.sorted().filter { held[$0] != wanted[$0] }
                    .map { PushObject(uri: $0, type: TYPE_CONTACT, data: wanted[$0]!) }
                let gone = held.keys.sorted().filter { wanted[$0] == nil }
                    .map { PushObject(uri: $0, type: TYPE_CONTACT, data: Data(), deleted: true) }
                let push = Array((changed + gone).prefix(batch))
                pass.lock.withLock {
                    pass.outcome.held = held.count
                    pass.outcome.sent = push.filter { !$0.deleted }.count
                    pass.outcome.removed = push.filter(\.deleted).count
                }
                let types = Array(Set(Array(reply.versions.keys) + [TYPE_KV, TYPE_CONTACT]))
                let round2 = buildSync(namespace: CONTACTS_NATIVE, requestId: id, round: 2, known: reply.versions,
                                       types: types, objects: push)
                for slice in (try? chunks(round2)) ?? [] { try? await send(slice) }
            }
            if reply.terminated { pass.finish(true) }
        }
        defer { drive.unroute(id) }
        let first = buildSync(namespace: CONTACTS_NATIVE, requestId: id, round: 0,
                              types: [TYPE_KV, TYPE_CONTACT, "contact_ranks", "sync_metadata"])
        let timeout = timeoutSeconds
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let already = pass.lock.withLock { () -> Bool in
                if pass.finished { return true }
                pass.done = c
                return false
            }
            if already { c.resume(returning: true); return }
            Task {
                do { try await self.send(first) } catch { pass.finish(false); return }
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                pass.finish(false)
            }
        }
        return ok ? pass.lock.withLock { pass.outcome } : nil
    }
}
