import Foundation
import Darwin

enum UnixSocketError: Error, CustomStringConvertible {
    case pathTooLong(String)
    case system(errno: Int32, call: String)
    case timeout
    case lineTooLong
    case closed

    var description: String {
        switch self {
        case .pathTooLong(let p): return "socket path too long for sun_path (max 103 bytes): \(p)"
        case .system(let e, let call): return "\(call) failed: \(String(cString: strerror(e))) (errno \(e))"
        case .timeout: return "socket operation timed out"
        case .lineTooLong: return "line exceeded maximum length"
        case .closed: return "connection closed"
        }
    }
}

/// Minimal blocking POSIX Unix-domain-socket helpers. Foundation/Darwin only; never prints or logs.
enum UnixSocket {
    private static func sysErr(_ call: String) -> UnixSocketError {
        .system(errno: errno, call: call)
    }

    private static func makeAddr(_ url: URL) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = url.path
        let bytes = Array(path.utf8CString) // includes NUL
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count <= cap else { throw UnixSocketError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = UInt8(bitPattern: b) }
        }
        return addr
    }

    /// Configures no-SIGPIPE and a send timeout (so writeAll cannot block forever).
    private static func configure(_ fd: Int32, timeout: TimeInterval) {
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func withSockaddr<T>(_ addr: inout sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    /// Creates a private (0700) parent directory, replaces any stale socket file,
    /// binds, chmods the socket 0600 and listens.
    static func listen(at url: URL) throws -> Int32 {
        var addr = try makeAddr(url)
        let dir = url.deletingLastPathComponent().path
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw UnixSocketError.system(errno: Int32((error as NSError).code), call: "createDirectory")
        }
        guard chmod(dir, 0o700) == 0 else { throw sysErr("chmod directory") }
        if unlink(url.path) != 0 && errno != ENOENT { throw sysErr("unlink") }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw sysErr("socket") }
        configure(fd, timeout: 5)
        guard withSockaddr(&addr, { bind(fd, $0, $1) }) == 0 else {
            let e = sysErr("bind"); Darwin.close(fd); throw e
        }
        guard chmod(url.path, 0o600) == 0 else {
            let e = sysErr("chmod socket"); Darwin.close(fd); throw e
        }
        guard Darwin.listen(fd, 8) == 0 else {
            let e = sysErr("listen"); Darwin.close(fd); throw e
        }
        return fd
    }

    /// Blocks until a client connects. The returned fd has no-SIGPIPE and a send timeout set.
    static func accept(_ listenFD: Int32) throws -> Int32 {
        while true {
            let c = Darwin.accept(listenFD, nil, nil)
            if c >= 0 {
                configure(c, timeout: 5)
                return c
            }
            if errno == EINTR { continue }
            throw sysErr("accept")
        }
    }

    static func connect(to url: URL, timeout: TimeInterval) throws -> Int32 {
        var addr = try makeAddr(url)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw sysErr("socket") }
        configure(fd, timeout: timeout)
        while true {
            if withSockaddr(&addr, { Darwin.connect(fd, $0, $1) }) == 0 { return fd }
            if errno == EINTR { continue }
            let e = sysErr("connect")
            Darwin.close(fd)
            throw e
        }
    }

    /// Reads up to the first `\n` (excluded from the result). Throws `.lineTooLong` once more
    /// than `max` bytes arrive without a newline, `.timeout` after `timeout` seconds overall,
    /// `.closed` if the peer closes first. Reads byte-wise so nothing past the newline is consumed.
    static func readLine(_ fd: Int32, max: Int, timeout: TimeInterval) throws -> Data {
        let deadline = Date().addingTimeInterval(timeout)
        var out = Data()
        var byte: UInt8 = 0
        while true {
            let ms = Swift.min(Swift.max(deadline.timeIntervalSinceNow * 1000, 0), Double(Int32.max)).rounded(.up)
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, Int32(ms))
            if pr < 0 {
                if errno == EINTR { continue }
                throw sysErr("poll")
            }
            if pr == 0 { throw UnixSocketError.timeout }
            let n = read(fd, &byte, 1)
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                throw sysErr("read")
            }
            if n == 0 { throw UnixSocketError.closed }
            if byte == 0x0A { return out }
            if out.count >= max { throw UnixSocketError.lineTooLong }
            out.append(byte)
        }
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let n = write(fd, base + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN { throw UnixSocketError.timeout }
                    if errno == EPIPE { throw UnixSocketError.closed }
                    throw sysErr("write")
                }
                offset += n
            }
        }
    }

    static func close(_ fd: Int32) {
        _ = Darwin.close(fd)
    }
}
