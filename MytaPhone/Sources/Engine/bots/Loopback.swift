import Foundation

/// A web server of one answer on 127.0.0.1, where a browser brings back what a sign-in gave. Ported from Visor's Loopback.
final class Loopback: @unchecked Sendable {
    private let fd: Int32
    let port: Int
    private let lock = NSLock()
    private var closed = false

    /// At `port` or, when it's taken or 0, any free one.
    init(port want: Int) throws {
        var found: (Int32, Int)?
        for p in want == 0 ? [0] : [want, 0] {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET)
            a.sin_port = in_port_t(p).bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let ok = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { s in
                bind(fd, s, size) == 0 && listen(fd, 4) == 0 && getsockname(fd, s, &size) == 0
            } }
            if ok { found = (fd, Int(in_port_t(bigEndian: a.sin_port))); break }
            Darwin.close(fd)
        }
        guard let found else { throw BotError(.failed, "no port for the sign-in") }
        fd = found.0; port = found.1
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    deinit { close() }
    func close() { if lock.withLock({ () -> Bool in defer { closed = true }; return !closed }) { Darwin.close(fd) } }

    /// The address the browser asked for, once it starts with `path`.
    func wait(_ path: String, seconds: Double = 600) async throws -> String {
        let until = Date().addingTimeInterval(seconds), got = Box("")
        while Date() < until {
            if !got.value.isEmpty { return "http://127.0.0.1:\(port)\(got.value)" }
            let client = accept(fd, nil, nil)
            if client < 0 {
                guard errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR || errno == ECONNABORTED else { throw BotError(.failed, "the sign-in's socket closed") }
                try await Task.sleep(nanoseconds: 200_000_000)
                continue
            }
            // A browser may open connections it says nothing on, so each is heard by itself.
            Thread.detachNewThread {
                let target = Self.answer(client, path)
                if target.hasPrefix(path) { got.change { $0 = target } }
            }
        }
        throw BotError(.failed, "the sign-in took too long")
    }

    private static func answer(_ client: Int32, _ path: String) -> String {
        defer { Darwin.close(client) }
        _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
        var one: Int32 = 1, wait = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var all = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while all.count < 32_768, !all.contains(10) {
            let n = recv(client, &buffer, buffer.count, 0)
            if n <= 0 { break }
            all.append(contentsOf: buffer[0..<n])
        }
        let line = String(decoding: all.prefix { $0 != 10 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        let target = line.count > 1 ? String(line[1]) : ""
        let page = "<!doctype html><meta name=viewport content='width=device-width'><body style='font:17px -apple-system;background:#000;color:#fff;display:grid;place-items:center;height:90vh'>Back to Myta"
        let reply = target.hasPrefix(path) ? "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)"
            : "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        _ = reply.withCString { Darwin.send(client, $0, strlen($0), 0) }
        return target
    }
}
