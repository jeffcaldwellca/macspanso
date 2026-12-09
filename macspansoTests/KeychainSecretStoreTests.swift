// macspansoTests/KeychainSecretStoreTests.swift
import XCTest
@testable import macspanso

/// Writes the real login Keychain, so it only runs with MACSPANSO_KEYCHAIN_TESTS=1.
final class KeychainSecretStoreTests: XCTestCase {
    func testRoundTrip() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MACSPANSO_KEYCHAIN_TESTS"] == "1")
        let store = KeychainSecretStore(service: "com.macspanso.secret.tests")
        let id = UUID()
        defer { try? store.delete(id: id) }
        let p = SecretPayload(value: "hunter2", protection: .protected, appSettings: ProtectionSettings(requireAuth: true, graceMinutes: 1))
        XCTAssertNil(try store.payload(for: id))
        try store.save(id: id, payload: p, label: "Test")
        XCTAssertEqual(try store.payload(for: id), p)
        XCTAssertEqual(try store.info(for: id), SecretItemInfo(id: id, label: "Test", orphanedSince: nil))
        XCTAssertTrue(try store.allItems().contains { $0.id == id })
        let d = Date(timeIntervalSince1970: 1_800_000_000)
        try store.setOrphanedSince(d, for: id)
        XCTAssertEqual(try store.info(for: id)?.orphanedSince, d)
        XCTAssertEqual(try store.payload(for: id), p)
        try store.setOrphanedSince(nil, for: id)
        XCTAssertNil(try store.info(for: id)?.orphanedSince)
        try store.setLabel("Renamed", for: id)
        XCTAssertEqual(try store.info(for: id)?.label, "Renamed")
        XCTAssertEqual(try store.payload(for: id), p)
        XCTAssertThrowsError(try store.setLabel("x", for: UUID()))
        try store.delete(id: id)
        XCTAssertNil(try store.payload(for: id))
    }
}
