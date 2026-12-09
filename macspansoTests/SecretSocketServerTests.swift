import XCTest
@testable import macspanso

final class SecretSocketServerTests: XCTestCase {
    private var dir: URL!
    private var sockURL: URL!
    private var server: SecretSocketServer?

    override func setUpWithError() throws {
        let tag = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ms-\(tag)")
        sockURL = dir.appendingPathComponent("s.sock")
    }

    override func tearDown() {
        server?.stop()
        server = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func startServer(_ handler: @escaping @Sendable (UUID) async -> SecretWireResponse) throws {
        let s = SecretSocketServer(socketURL: sockURL, handler: handler)
        try s.start()
        server = s
    }

    private func client() -> HelperClient {
        HelperClient(socketURL: sockURL, launchApp: {}, connectRetry: 0.5, replyTimeout: 3)
    }

    func testValueEndToEnd() throws {
        let expected = UUID()
        try startServer { id in id == expected ? .value("hunter2 ✓") : .failure(.missing) }
        XCTAssertEqual(client().fetch(expected), "hunter2 ✓")
        XCTAssertNil(client().fetch(UUID()))
    }

    func testDeniedReturnsNil() throws {
        try startServer { _ in .failure(.denied) }
        XCTAssertNil(client().fetch(UUID()))
    }

    func testMalformedRequestGetsErrError() throws {
        let called = expectation(description: "handler")
        called.isInverted = true
        try startServer { _ in called.fulfill(); return .value("x") }
        let fd = try UnixSocket.connect(to: sockURL, timeout: 2)
        defer { UnixSocket.close(fd) }
        try UnixSocket.writeAll(fd, Data("HELLO\n".utf8))
        let line = try UnixSocket.readLine(fd, max: 100, timeout: 2)
        XCTAssertEqual(String(data: line, encoding: .utf8), "ERR error")
        wait(for: [called], timeout: 0.2)
    }

    func testSlowHandlerDoesNotBlockOtherConnections() throws {
        let slow = UUID()
        try startServer { id in
            if id == slow { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            return .value(id == slow ? "slow" : "fast")
        }
        let slowDone = expectation(description: "slow")
        let url = sockURL!
        DispatchQueue.global().async {
            let slowClient = HelperClient(socketURL: url, launchApp: {}, connectRetry: 0.5, replyTimeout: 3)
            XCTAssertEqual(slowClient.fetch(slow), "slow")
            slowDone.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.1)
        let start = Date()
        XCTAssertEqual(client().fetch(UUID()), "fast")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
        wait(for: [slowDone], timeout: 5)
    }

    func testConnectionsOverTheCapAreClosedImmediately() async throws {
        let gate = HandlerGate()
        let s = SecretSocketServer(socketURL: sockURL, maxConnections: 3) { _ in
            await gate.wait()
            return .value("ok")
        }
        try s.start()
        server = s

        var held: [Int32] = []
        defer { held.forEach(UnixSocket.close) }
        for _ in 0..<3 {
            let fd = try UnixSocket.connect(to: sockURL, timeout: 2)
            try UnixSocket.writeAll(fd, SecretWire.encodeRequest(UUID()))
            held.append(fd)
        }
        // All three are accepted, counted and parked in the handler.
        let deadline = Date().addingTimeInterval(5)
        while await gate.arrived < 3, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        let arrived = await gate.arrived
        XCTAssertEqual(arrived, 3)

        let over = try UnixSocket.connect(to: sockURL, timeout: 2)
        defer { UnixSocket.close(over) }
        try? UnixSocket.writeAll(over, SecretWire.encodeRequest(UUID()))
        XCTAssertThrowsError(try UnixSocket.readLine(over, max: 100, timeout: 2)) { error in
            guard case UnixSocketError.closed = error else { return XCTFail("expected .closed, got \(error)") }
        }

        await gate.release()
        for fd in held {
            let line = try UnixSocket.readLine(fd, max: 100, timeout: 2)
            XCTAssertEqual(SecretWire.parseResponse(line), .value("ok"))
        }
        // Slots are freed once replies are written.
        let url = sockURL!
        let after = await Task.detached {
            HelperClient(socketURL: url, launchApp: {}, connectRetry: 0.5, replyTimeout: 3).fetch(UUID())
        }.value
        XCTAssertEqual(after, "ok")
    }

    func testStopEndsAcceptLoopPromptlyAndRemovesSocket() throws {
        try startServer { _ in .value("x") }
        let s = try XCTUnwrap(server)
        XCTAssertTrue(s.isAcceptLoopRunning)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sockURL.path))
        let start = Date()
        s.stop()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
        XCTAssertFalse(s.isAcceptLoopRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sockURL.path))
        XCTAssertThrowsError(try UnixSocket.connect(to: sockURL, timeout: 1))
        s.stop() // idempotent
    }

    func testSocketDirectoryIsPrivate() throws {
        try startServer { _ in .value("x") }
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    /// Real gate behind the real server: the request hops to the main actor without the
    /// server blocking it (the client runs off the main thread while the test awaits).
    @MainActor
    func testEndToEndThroughSecretAccess() async throws {
        let store = InMemorySecretStore()
        let id = UUID()
        let settings = ProtectionSettings(requireAuth: true, graceMinutes: 2)
        store.items[id] = (SecretPayload(value: "pw", protection: .useAppSetting, appSettings: settings),
                           "macspanso: :pw", nil)
        let auth = FakeAuthenticator()
        let grace = GraceWindow()
        let access = SecretAccess(store: store,
                                  settings: InMemoryProtectionSettingsStore(loadResult: .loaded(settings)),
                                  authenticator: auth, grace: grace, notifier: FakeNotifier(),
                                  focus: FakeFocus())
        try startServer { await access.value(for: $0, purpose: .expand) }
        let url = sockURL!
        let fetch: @Sendable () -> String? = {
            HelperClient(socketURL: url, launchApp: {}, connectRetry: 0.5, replyTimeout: 3).fetch(id)
        }
        let value = await Task.detached { fetch() }.value
        XCTAssertEqual(value, "pw")
        XCTAssertEqual(auth.calls, 1)
        auth.result = false
        grace.clear()
        let denied = await Task.detached { fetch() }.value
        XCTAssertNil(denied)
    }
}

/// Parks handler calls until released, counting arrivals.
private actor HandlerGate {
    private(set) var arrived = 0
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        arrived += 1
        if open { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        open = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
