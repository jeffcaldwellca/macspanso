import XCTest
@testable import macspanso

final class SecretWireTests: XCTestCase {
    private var tmpDir: URL!

    override func setUpWithError() throws {
        let rand = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("ms-\(rand)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func mode(_ u: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as! NSNumber).intValue
    }

    func testRequestRoundTrip() {
        let id = UUID()
        let data = SecretWire.encodeRequest(id)
        XCTAssertEqual(String(data: data, encoding: .utf8), "GET \(id.uuidString)\n")
        XCTAssertEqual(SecretWire.parseRequest(data), id)
    }

    func testParseRequestWithoutNewlineAndLowercase() {
        let id = UUID()
        XCTAssertEqual(SecretWire.parseRequest(Data("GET \(id.uuidString)".utf8)), id)
        XCTAssertEqual(SecretWire.parseRequest(Data("GET \(id.uuidString.lowercased())\n".utf8)), id)
    }

    func testParseRequestRejectsGarbage() {
        XCTAssertNil(SecretWire.parseRequest(Data("GET nope\n".utf8)))
        XCTAssertNil(SecretWire.parseRequest(Data("PUT \(UUID().uuidString)\n".utf8)))
        XCTAssertNil(SecretWire.parseRequest(Data("GET  \(UUID().uuidString)\n".utf8)))
        XCTAssertNil(SecretWire.parseRequest(Data("GET \(UUID().uuidString) extra\n".utf8)))
        XCTAssertNil(SecretWire.parseRequest(Data()))
        XCTAssertNil(SecretWire.parseRequest(Data([0xff, 0xfe])))
    }

    func testResponseRoundTrip() {
        let all: [SecretWireResponse] = [.value("hunter2"), .failure(.missing), .failure(.unknown),
                                         .failure(.denied), .failure(.retype), .failure(.error)]
        for r in all {
            XCTAssertEqual(SecretWire.parseResponse(SecretWire.encodeResponse(r)), r)
        }
    }

    func testResponseFormat() {
        XCTAssertEqual(String(data: SecretWire.encodeResponse(.value("hi")), encoding: .utf8), "OK aGk=\n")
        XCTAssertEqual(String(data: SecretWire.encodeResponse(.failure(.denied)), encoding: .utf8), "ERR denied\n")
    }

    func testParseResponseRejectsBad() {
        XCTAssertNil(SecretWire.parseResponse(Data("OK !!!notbase64\n".utf8)))
        XCTAssertNil(SecretWire.parseResponse(Data("OK /w==\n".utf8))) // 0xff, not UTF-8
        XCTAssertNil(SecretWire.parseResponse(Data("HELLO\n".utf8)))
        XCTAssertEqual(SecretWire.parseResponse(Data("ERR bogus\n".utf8)), .failure(.error))
        XCTAssertEqual(SecretWire.parseResponse(Data("OK aGk=".utf8)), .value("hi"))
    }

    func testValuesSurviveWire() {
        for v in ["pässwörd 🔑", "line1\nline2", String(repeating: "a", count: 4096), ""] {
            XCTAssertEqual(SecretWire.parseResponse(SecretWire.encodeResponse(.value(v))), .value(v))
        }
    }

    func testSocketURL() {
        let u = SecretWire.socketURL(appSupport: URL(fileURLWithPath: "/x/Application Support"))
        XCTAssertEqual(u.path, "/x/Application Support/macspanso/run/secret.sock")
    }

    func testListenCreatesPrivateDirectory() throws {
        let sock = tmpDir.appendingPathComponent("s.sock")
        let fd = try UnixSocket.listen(at: sock)
        defer { UnixSocket.close(fd) }
        XCTAssertEqual(try mode(tmpDir), 0o700)
        XCTAssertEqual(try mode(sock), 0o600)
    }

    func testListenTightensExistingDirectoryAndReplacesStaleSocket() throws {
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        let sock = tmpDir.appendingPathComponent("s.sock")
        UnixSocket.close(try UnixSocket.listen(at: sock)) // leaves stale file
        let fd = try UnixSocket.listen(at: sock)
        defer { UnixSocket.close(fd) }
        XCTAssertEqual(try mode(tmpDir), 0o700)
    }

    func testListenThrowsWhenPathTooLong() {
        let long = tmpDir.appendingPathComponent(String(repeating: "x", count: 120) + ".sock")
        XCTAssertThrowsError(try UnixSocket.listen(at: long)) { e in
            guard case UnixSocketError.pathTooLong = e else { return XCTFail("\(e)") }
        }
    }

    func testSocketRoundTrip() throws {
        let sock = tmpDir.appendingPathComponent("s.sock")
        let lfd = try UnixSocket.listen(at: sock)
        defer { UnixSocket.close(lfd) }
        let id = UUID()
        let served = expectation(description: "served")
        var received: UUID?
        Thread.detachNewThread {
            if let c = try? UnixSocket.accept(lfd) {
                if let line = try? UnixSocket.readLine(c, max: 256, timeout: 5) {
                    received = SecretWire.parseRequest(line)
                    try? UnixSocket.writeAll(c, SecretWire.encodeResponse(.value("s3cret")))
                }
                UnixSocket.close(c)
            }
            served.fulfill()
        }
        let cfd = try UnixSocket.connect(to: sock, timeout: 5)
        defer { UnixSocket.close(cfd) }
        try UnixSocket.writeAll(cfd, SecretWire.encodeRequest(id))
        let reply = try UnixSocket.readLine(cfd, max: 1024, timeout: 5)
        wait(for: [served], timeout: 5)
        XCTAssertEqual(received, id)
        XCTAssertEqual(SecretWire.parseResponse(reply), .value("s3cret"))
    }

    func testReadLineLimitAndTimeout() throws {
        let sock = tmpDir.appendingPathComponent("s.sock")
        let lfd = try UnixSocket.listen(at: sock)
        defer { UnixSocket.close(lfd) }
        let cfd = try UnixSocket.connect(to: sock, timeout: 5)
        defer { UnixSocket.close(cfd) }
        let sfd = try UnixSocket.accept(lfd)
        defer { UnixSocket.close(sfd) }

        try UnixSocket.writeAll(cfd, Data("0123456789".utf8))
        XCTAssertThrowsError(try UnixSocket.readLine(sfd, max: 5, timeout: 1)) { e in
            guard case UnixSocketError.lineTooLong = e else { return XCTFail("\(e)") }
        }

        let c2 = try UnixSocket.connect(to: sock, timeout: 5)
        defer { UnixSocket.close(c2) }
        let s2 = try UnixSocket.accept(lfd)
        defer { UnixSocket.close(s2) }
        XCTAssertThrowsError(try UnixSocket.readLine(s2, max: 100, timeout: 0.2)) { e in
            guard case UnixSocketError.timeout = e else { return XCTFail("\(e)") }
        }
    }

    func testReadLineClosedPeer() throws {
        let sock = tmpDir.appendingPathComponent("s.sock")
        let lfd = try UnixSocket.listen(at: sock)
        defer { UnixSocket.close(lfd) }
        let cfd = try UnixSocket.connect(to: sock, timeout: 5)
        let sfd = try UnixSocket.accept(lfd)
        defer { UnixSocket.close(sfd) }
        UnixSocket.close(cfd)
        XCTAssertThrowsError(try UnixSocket.readLine(sfd, max: 100, timeout: 1)) { e in
            guard case UnixSocketError.closed = e else { return XCTFail("\(e)") }
        }
    }
}

// MARK: - Redacted descriptions (F-1)

final class RedactedDescriptionTests: XCTestCase {
    private let value = "hunter2-very-secret"

    private func renderings(_ x: Any) -> [String] {
        var dumped = ""
        dump(x, to: &dumped)
        return ["\(x)", String(describing: x), String(reflecting: x), dumped]
    }

    private func assertRedacted(_ x: Any, file: StaticString = #filePath, line: UInt = #line) {
        for (i, s) in renderings(x).enumerated() {
            XCTAssertFalse(s.contains(value), "rendering \(i) leaks the value", file: file, line: line)
            XCTAssertTrue(s.contains("<redacted>"), "rendering \(i) isn't redacted", file: file, line: line)
        }
    }

    func testWireResponseValueIsRedacted() {
        assertRedacted(SecretWireResponse.value(value))
        // Inside containers too (e.g. an XCTAssertEqual failure message on an optional or array).
        assertRedacted(Optional(SecretWireResponse.value(value)) as Any)
        assertRedacted([SecretWireResponse.value(value)])
    }

    func testWireResponseFailureStillShowsTheCode() {
        let r = SecretWireResponse.failure(.denied)
        XCTAssertTrue("\(r)".contains("denied"))
        XCTAssertTrue(String(reflecting: r).contains("denied"))
    }

    func testPayloadValueIsRedacted() {
        let p = SecretPayload(value: value, protection: .protected,
                              appSettings: ProtectionSettings(requireAuth: true, graceMinutes: 2))
        assertRedacted(p)
        assertRedacted([p])
        XCTAssertTrue(String(reflecting: p).contains("protected"))
    }

    func testEditorStateValueIsRedacted() {
        let state = SecretEditState(isSecret: true, existingID: UUID(), newValue: value, override: .protected,
                                    originalOverride: .protected, isMissingOnThisMac: false)
        assertRedacted(state)
        assertRedacted(SecretEditState.SavePlan.writeSecret(id: UUID(), value: value, overrideChanged: false))
    }
}
