import Foundation
import Network

/// The glasses' own socket on Wi-Fi. It carries raw SDUs, framed exactly as on Bluetooth.
public final class TcpTransport: Transport, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let meter: WireLog?

    private let lock = NSLock()
    private var connection: NWConnection?
    private var stream: SduStream?

    private static let CONNECT_TIMEOUT_SECONDS: TimeInterval = 10.0

    public init(host: String, port: Int, meter: WireLog? = nil) {
        self.host = host
        self.port = port
        self.meter = meter
    }

    public func connect() async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw TransportConnectException(.badAddress, "invalid port \(port)")
        }
        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
        }
        let conn = NWConnection(
            host: NWEndpoint.Host(host),
            port: nwPort,
            using: params
        )
        let queue = DispatchQueue(label: "com.myta.tcp.\(host).\(port)")

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let settled = LockBox(false)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.CONNECT_TIMEOUT_SECONDS)
            timer.setEventHandler {
                if settled.exchange(true) == false {
                    conn.cancel()
                    cont.resume(throwing: TransportConnectException(
                        .noAnswer,
                        "nothing answered on \(self.host):\(self.port) (timed out)"
                    ))
                }
            }
            timer.resume()

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if settled.exchange(true) == false {
                        timer.cancel()
                        cont.resume()
                    }
                case .failed(let error):
                    if settled.exchange(true) == false {
                        timer.cancel()
                        conn.cancel()
                        cont.resume(throwing: TransportConnectException(
                            .noAnswer,
                            "nothing answered on \(self.host):\(self.port) (\(error.localizedDescription))",
                            cause: error
                        ))
                    }
                case .cancelled:
                    if settled.exchange(true) == false {
                        timer.cancel()
                        cont.resume(throwing: TransportConnectException(
                            .noAnswer,
                            "connection cancelled on \(self.host):\(self.port)"
                        ))
                    }
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }

        let channel = NWByteChannel(connection: conn)
        let sduStream = SduStream(channel: channel, wireLog: meter)
        lock.withLock {
            self.connection = conn
            self.stream = sduStream
        }
    }

    public func send(_ frame: Data) async throws {
        try await open().send(frame)
    }

    public func receive() async throws -> Data {
        try await open().receive()
    }

    public func close() {
        let conn: NWConnection? = lock.withLock {
            let c = connection
            connection = nil
            stream = nil
            return c
        }
        conn?.cancel()
    }

    private func open() throws -> SduStream {
        try lock.withLock {
            guard let s = stream else {
                throw TransportClosedException("not connected")
            }
            return s
        }
    }
}

/// Bridges `NWConnection` to `AsyncByteChannel` with an internal read buffer.
private final class NWByteChannel: AsyncByteChannel, @unchecked Sendable {
    private let connection: NWConnection
    private let lock = NSLock()
    private var buffer = Data()

    init(connection: NWConnection) {
        self.connection = connection
    }

    func readExactly(_ count: Int) async throws -> Data {
        if count == 0 { return Data() }
        while true {
            let chunk: Data? = lock.withLock {
                if buffer.count >= count {
                    let out = Data(buffer.prefix(count))
                    buffer.removeFirst(count)
                    return out
                }
                return nil
            }
            if let chunk { return chunk }

            let next = try await receiveChunk()
            if next.isEmpty {
                let have = lock.withLock { buffer.count }
                throw TransportClosedException("the peer closed the link after \(have) of \(count) bytes")
            }
            lock.withLock { buffer.append(next) }
        }
    }

    private func receiveChunk() async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, isComplete, error in
                if let error {
                    cont.resume(throwing: TransportClosedException("the link went away while reading", cause: error))
                    return
                }
                if let data, !data.isEmpty {
                    cont.resume(returning: data)
                    return
                }
                if isComplete {
                    cont.resume(returning: Data())
                    return
                }
                cont.resume(returning: Data())
            }
        }
    }

    func writeAll(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: TransportClosedException("the link went away while sending", cause: error))
                } else {
                    cont.resume()
                }
            })
        }
    }

    func close() {
        connection.cancel()
    }
}

private final class LockBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) { self.value = value }

    func exchange(_ newValue: T) -> T {
        lock.withLock {
            let old = value
            value = newValue
            return old
        }
    }
}
