import XCTest
@testable import macspanso

final class HelperClientTests: XCTestCase {
    private var dir: URL!
    private var sockURL: URL!
    private var listenFDs: [Int32] = []
    private let fdLock = NSLock()

    override func setUpWithError() throws {
        let tag = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ms-\(tag)")
        sockURL = dir.appendingPathComponent("s.sock")
    }

    override func tearDown() {
        fdLock.lock()
        for fd in listenFDs { UnixSocket.close(fd) }
        listenFDs = []
        fdLock.unlock()
        try? FileManager.default.removeItem(at: dir)
    }

    /// Starts a server on a background thread; `handler` receives each accepted fd and must close it.
    private func startServer(_ handler: @escaping (Int32) -> Void) throws {
        let fd = try UnixSocket.listen(at: sockURL)
        fdLock.lock(); listenFDs.append(fd); fdLock.unlock()
        Thread.detachNewThread {
            while let c = try? UnixSocket.accept(fd) { handler(c) }
        }
    }

    private func reply(_ r: SecretWireResponse) -> (Int32) -> Void {
        return { c in
            _ = try? UnixSocket.readLine(c, max: 100, timeout: 2)
            try? UnixSocket.writeAll(c, SecretWire.encodeResponse(r))
            UnixSocket.close(c)
        }
    }

    func testReturnsValue() throws {
        try startServer(reply(.value("hunter2")))
        let client = HelperClient(socketURL: sockURL, launchApp: {}, replyTimeout: 2)
        XCTAssertEqual(client.fetch(UUID()), "hunter2")
    }

    func testErrReplyReturnsNil() throws {
        try startServer(reply(.failure(.denied)))
        let client = HelperClient(socketURL: sockURL, launchApp: {}, replyTimeout: 2)
        XCTAssertNil(client.fetch(UUID()))
    }

    func testMalformedReplyReturnsNil() throws {
        try startServer { c in
            _ = try? UnixSocket.readLine(c, max: 100, timeout: 2)
            try? UnixSocket.writeAll(c, Data("garbage\n".utf8))
            UnixSocket.close(c)
        }
        let client = HelperClient(socketURL: sockURL, launchApp: {}, replyTimeout: 2)
        XCTAssertNil(client.fetch(UUID()))
    }

    func testLaunchAppCalledOnceAndRetryConnects() throws {
        let launches = LockedCounter()
        let client = HelperClient(socketURL: sockURL, launchApp: {
            launches.increment()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                try? self.startServer(self.reply(.value("late")))
            }
        }, connectRetry: 5, replyTimeout: 2)
        XCTAssertEqual(client.fetch(UUID()), "late")
        XCTAssertEqual(launches.value, 1)
    }

    func testNoServerReturnsNilWithinConnectRetry() {
        let launches = LockedCounter()
        let client = HelperClient(socketURL: sockURL, launchApp: { launches.increment() },
                                  connectRetry: 1, replyTimeout: 2)
        let start = Date()
        XCTAssertNil(client.fetch(UUID()))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertEqual(launches.value, 1)
    }

    func testSilentServerTimesOut() throws {
        try startServer { c in
            Thread.sleep(forTimeInterval: 2)
            UnixSocket.close(c)
        }
        let client = HelperClient(socketURL: sockURL, launchApp: {}, replyTimeout: 0.5)
        let start = Date()
        XCTAssertNil(client.fetch(UUID()))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.8)
    }
}

private final class LockedCounter {
    private let lock = NSLock()
    private var n = 0
    func increment() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

// MARK: - Relaunch target (M-4)

final class HelperLaunchTests: XCTestCase {
    private let fallback = ["-g", "-b", "com.macspanso.macspanso"]

    private func args(_ path: String) -> [String] {
        HelperLaunch.openArguments(forHelperAt: URL(fileURLWithPath: path))
    }

    func testHelperInsideAnAppOpensThatApp() {
        XCTAssertEqual(args("/Applications/macspanso.app/Contents/MacOS/macspanso-secret"),
                       ["-g", "/Applications/macspanso.app"])
        XCTAssertEqual(args("/Users/a/Dev Builds/Debug/mac spanso.app/Contents/MacOS/macspanso-secret"),
                       ["-g", "/Users/a/Dev Builds/Debug/mac spanso.app"])
    }

    func testHelperOutsideContentsMacOSFallsBackToBundleID() {
        XCTAssertEqual(args("/usr/local/bin/macspanso-secret"), fallback)
        XCTAssertEqual(args("/Applications/macspanso.app/Contents/Helpers/macspanso-secret"), fallback)
        XCTAssertEqual(args("/Applications/macspanso.app/Contents/MacOS/sub/macspanso-secret"), fallback)
        XCTAssertEqual(args("/Applications/macspanso/Contents/MacOS/macspanso-secret"), fallback)
        XCTAssertEqual(args("/.app/Contents/MacOS/macspanso-secret"), fallback)
    }

    func testArgumentZeroIsResolvedThroughSymlinks() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ms-launch-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: dir) }
        let macOS = dir.appendingPathComponent("Test.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let helper = macOS.appendingPathComponent("macspanso-secret")
        try Data().write(to: helper)
        let bin = dir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let link = bin.appendingPathComponent("macspanso-secret")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: helper)

        XCTAssertEqual(HelperLaunch.openArguments(argumentZero: link.path),
                       ["-g", dir.appendingPathComponent("Test.app").path])
        XCTAssertEqual(HelperLaunch.openArguments(argumentZero: ""), fallback)
    }
}
