import Foundation
import Network
@testable import Engine

/// A server on this machine that answers as a bot's would.
final class StandIn: @unchecked Sendable {
    struct Request { let method: String, path: String, headers: [String: String], body: Data
        var json: JSON { botObject(body) ?? [:] } }
    struct Reply { var code = 200; var body = Data(); var type = "application/json"; var location = ""
        static func json(_ o: Any, _ code: Int = 200) -> Reply { Reply(code: code, body: botJson(o)) }
        static func events(_ all: [Any]) -> Reply { Reply(body: Data(all.map { "data: " + String(decoding: botJson($0), as: UTF8.self) + "\n\n" }.joined().utf8), type: "text/event-stream") } }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "standin")
    private let lock = NSLock()
    private var all: [Request] = []
    var seen: [Request] { lock.withLock { all } }
    private(set) var port = 0
    var http: String { "http://127.0.0.1:\(port)" }
    var ws: String { "ws://127.0.0.1:\(port)" }

    private init(_ p: NWParameters) throws { listener = try NWListener(using: p) }
    private func start() {
        let up = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { up.signal() } }
        listener.start(queue: queue)
        up.wait()
        port = Int(listener.port!.rawValue)
    }
    func stop() { listener.cancel() }

    static func http(_ answer: @escaping (Request) -> Reply) throws -> StandIn {
        let s = try StandIn(.tcp)
        s.listener.newConnectionHandler = { c in c.start(queue: s.queue); s.read(c, Data(), answer) }
        s.start()
        return s
    }

    private func read(_ c: NWConnection, _ got: Data, _ answer: @escaping (Request) -> Reply) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { d, _, done, e in
            let all = got + (d ?? Data())
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: all[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                var h: [String: String] = [:]
                for l in lines.dropFirst() { if let i = l.firstIndex(of: ":") { h[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
                let need = Int(h["content-length"] ?? "0") ?? 0
                if all.count - end.upperBound >= need {
                    let first = lines[0].split(separator: " ").map(String.init)
                    let r = Request(method: first[0], path: first[1], headers: h, body: Data(all[end.upperBound...].prefix(need)))
                    self.lock.withLock { self.all.append(r) }
                    let a = answer(r)
                    let head = "HTTP/1.1 \(a.code) X\r\nContent-Type: \(a.type)\r\nContent-Length: \(a.body.count)\r\n\(a.location.isEmpty ? "" : "Location: \(a.location)\r\n")Connection: close\r\n\r\n"
                    return c.send(content: Data(head.utf8) + a.body, completion: .contentProcessed { _ in c.cancel() })
                }
            }
            if done || e != nil { return c.cancel() }
            self.read(c, all, answer)
        }
    }

    /// A WebSocket server: `heard` gets each message and a way to answer; `opened` runs as one connects.
    static func socket(opened: @escaping (@escaping (Data, Bool) -> Void) -> Void = { _ in }, heard: @escaping (Data, @escaping (Data, Bool) -> Void) -> Void) throws -> StandIn {
        let p = NWParameters.tcp, o = NWProtocolWebSocket.Options()
        o.autoReplyPing = true
        p.defaultProtocolStack.applicationProtocols.insert(o, at: 0)
        let s = try StandIn(p)
        s.listener.newConnectionHandler = { c in
            let say: (Data, Bool) -> Void = { d, text in
                c.send(content: d, contentContext: .init(identifier: "m", metadata: [NWProtocolWebSocket.Metadata(opcode: text ? .text : .binary)]), isComplete: true, completion: .idempotent)
            }
            c.stateUpdateHandler = { if case .ready = $0 { opened(say) } }
            c.start(queue: s.queue)
            func next() { c.receiveMessage { d, _, _, e in if let d, !d.isEmpty { heard(d, say) }; if e == nil { next() } } }
            next()
        }
        s.start()
        return s
    }
}
