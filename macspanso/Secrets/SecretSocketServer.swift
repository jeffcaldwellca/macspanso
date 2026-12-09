import Foundation
import Darwin

/// Answers `GET <UUID>` requests from the `macspanso-secret` helper on a Unix socket.
/// One request per connection. Accepting runs on a dedicated thread, reading and writing on a
/// background queue, and the async handler runs in a `Task` (it hops to the main actor
/// itself), so the main thread never blocks on socket I/O. Never logs.
/// Mutable state is guarded by `lock`.
final class SecretSocketServer: @unchecked Sendable {
    private let socketURL: URL
    private let handler: @Sendable (UUID) async -> SecretWireResponse
    private let connectionQueue = DispatchQueue(label: "com.macspanso.secret-socket.connections",
                                                attributes: .concurrent)
    private let lock = NSLock()
    private var running = false
    private var acceptLoopRunning = false
    private var wakeWriteFD: Int32 = -1
    private var acceptExited: DispatchSemaphore?
    /// Identity of the socket file we bound, so stop() never unlinks someone else's.
    private var boundInode: (dev: dev_t, ino: ino_t)?

    /// How long the accept loop's poll() waits before re-checking the stop flag (backstop for
    /// the wake pipe).
    private let pollIntervalMS: Int32 = 250
    /// Back-off after a failed accept (e.g. EMFILE) so the loop doesn't spin.
    private let acceptErrorBackoff: TimeInterval = 0.1
    /// Connections beyond this many in flight are closed immediately.
    let maxConnections: Int
    private var activeConnections = 0
    private let requestTimeout: TimeInterval = 5

    init(socketURL: URL, maxConnections: Int = 8,
         handler: @escaping @Sendable (UUID) async -> SecretWireResponse) {
        self.socketURL = socketURL
        self.maxConnections = maxConnections
        self.handler = handler
    }

    var isAcceptLoopRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return acceptLoopRunning
    }

    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }

        let listenFD = try UnixSocket.listen(at: socketURL)
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else {
            let e = UnixSocketError.system(errno: errno, call: "pipe")
            UnixSocket.close(listenFD)
            unlink(socketURL.path)
            throw e
        }
        var st = stat()
        if stat(socketURL.path, &st) == 0 { boundInode = (st.st_dev, st.st_ino) }

        let exited = DispatchSemaphore(value: 0)
        running = true
        acceptLoopRunning = true
        wakeWriteFD = fds[1]
        acceptExited = exited
        let wakeReadFD = fds[0]

        let thread = Thread { [self] in
            acceptLoop(listenFD: listenFD, wakeReadFD: wakeReadFD)
            UnixSocket.close(listenFD)
            UnixSocket.close(wakeReadFD)
            lock.lock()
            acceptLoopRunning = false
            lock.unlock()
            exited.signal()
        }
        thread.name = "macspanso secret socket"
        thread.start()
    }

    /// Stops accepting, waits briefly for the accept thread to exit, and removes the socket
    /// file. In-flight requests still get their reply. Idempotent.
    func stop() {
        lock.lock()
        guard running else { lock.unlock(); return }
        running = false
        let wakeFD = wakeWriteFD
        let exited = acceptExited
        wakeWriteFD = -1
        acceptExited = nil
        let inode = boundInode
        boundInode = nil
        lock.unlock()

        var byte: UInt8 = 1
        _ = write(wakeFD, &byte, 1)
        _ = exited?.wait(timeout: .now() + 2)
        UnixSocket.close(wakeFD)

        var st = stat()
        if let inode, stat(socketURL.path, &st) == 0, st.st_dev == inode.dev, st.st_ino == inode.ino {
            unlink(socketURL.path)
        }
    }

    private var shouldRun: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    private func acceptLoop(listenFD: Int32, wakeReadFD: Int32) {
        while shouldRun {
            var pfds = [pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
                        pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0)]
            let pr = poll(&pfds, 2, pollIntervalMS)
            if pr < 0 {
                if errno == EINTR { continue }
                return
            }
            if pr == 0 { continue }
            if pfds[1].revents != 0 { return }
            guard pfds[0].revents & Int16(POLLIN) != 0 else {
                if pfds[0].revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { return }
                continue
            }
            guard let client = try? UnixSocket.accept(listenFD) else {
                Thread.sleep(forTimeInterval: acceptErrorBackoff)
                continue
            }
            guard reserveConnection() else {
                UnixSocket.close(client)
                continue
            }
            connectionQueue.async { [self] in serve(client) }
        }
    }

    /// Reads one request line; malformed → `ERR error`. Otherwise asks the handler in a Task
    /// and writes the reply back on the connection queue.
    private func serve(_ fd: Int32) {
        guard let line = try? UnixSocket.readLine(fd, max: 128, timeout: requestTimeout),
              let id = SecretWire.parseRequest(line) else {
            respond(.failure(.error), to: fd)
            return
        }
        let handler = self.handler
        let queue = connectionQueue
        Task.detached { [self] in
            let response = await handler(id)
            queue.async { [self] in respond(response, to: fd) }
        }
    }

    /// Writes the reply, closes the connection and frees its slot.
    private func respond(_ response: SecretWireResponse, to fd: Int32) {
        try? UnixSocket.writeAll(fd, SecretWire.encodeResponse(response))
        UnixSocket.close(fd)
        lock.lock()
        activeConnections -= 1
        lock.unlock()
    }

    private func reserveConnection() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard activeConnections < maxConnections else { return false }
        activeConnections += 1
        return true
    }
}
