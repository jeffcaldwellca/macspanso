// macspansoTests/ProtectionPolicyTests.swift
import XCTest
@testable import macspanso

final class ProtectionPolicyTests: XCTestCase {
    private func s(_ r: Bool, _ g: Int) -> ProtectionSettings { ProtectionSettings(requireAuth: r, graceMinutes: g) }

    func testIsProtected() {
        for unreadable in [false, true] {
            XCTAssertTrue(ProtectionPolicy.isProtected(override: .protected, effective: s(false, 2), settingsUnreadable: unreadable))
        }
        XCTAssertFalse(ProtectionPolicy.isProtected(override: .notProtected, effective: s(true, 2), settingsUnreadable: false))
        XCTAssertTrue(ProtectionPolicy.isProtected(override: .notProtected, effective: s(false, 2), settingsUnreadable: true))
        XCTAssertTrue(ProtectionPolicy.isProtected(override: .useAppSetting, effective: s(true, 2), settingsUnreadable: false))
        XCTAssertFalse(ProtectionPolicy.isProtected(override: .useAppSetting, effective: s(false, 2), settingsUnreadable: false))
        XCTAssertTrue(ProtectionPolicy.isProtected(override: .useAppSetting, effective: s(false, 2), settingsUnreadable: true))
    }

    func testEffectiveSettings() {
        XCTAssertEqual(ProtectionPolicy.effectiveSettings(item: .loaded(s(false, 15)), payloadCopies: [s(true, 2)]), s(true, 2))
        XCTAssertEqual(ProtectionPolicy.effectiveSettings(item: .missing, payloadCopies: [s(true, 5)]), s(true, 5))
        XCTAssertEqual(ProtectionPolicy.effectiveSettings(item: .missing, payloadCopies: []), s(false, 2))
        XCTAssertTrue(ProtectionPolicy.effectiveSettings(item: .unreadable, payloadCopies: []).requireAuth)
        XCTAssertEqual(ProtectionPolicy.effectiveSettings(item: .loaded(s(false, 15)), payloadCopies: [s(false, 5), s(false, 1)]).graceMinutes, 1)
    }

    func testSettingsDowngrade() {
        XCTAssertTrue(ProtectionPolicy.isDowngrade(from: s(true, 2), to: s(false, 2)))
        XCTAssertTrue(ProtectionPolicy.isDowngrade(from: s(true, 2), to: s(true, 5)))
        XCTAssertFalse(ProtectionPolicy.isDowngrade(from: s(true, 5), to: s(true, 2)))
        XCTAssertFalse(ProtectionPolicy.isDowngrade(from: s(false, 2), to: s(true, 2)))
    }

    func testOverrideDowngrade() {
        XCTAssertTrue(ProtectionPolicy.isDowngrade(from: .protected, to: .notProtected, appRequiresAuth: true))
        XCTAssertTrue(ProtectionPolicy.isDowngrade(from: .protected, to: .useAppSetting, appRequiresAuth: false))
        XCTAssertFalse(ProtectionPolicy.isDowngrade(from: .protected, to: .useAppSetting, appRequiresAuth: true))
        XCTAssertFalse(ProtectionPolicy.isDowngrade(from: .notProtected, to: .protected, appRequiresAuth: false))
        XCTAssertTrue(ProtectionPolicy.isDowngrade(from: .useAppSetting, to: .notProtected, appRequiresAuth: true))
        XCTAssertFalse(ProtectionPolicy.isDowngrade(from: .useAppSetting, to: .notProtected, appRequiresAuth: false))
    }

    func testOverrideTitles() {
        XCTAssertEqual(ProtectionOverride.allCases.map(\.title), ["Use app setting", "Protected", "Not protected"])
    }

    func testInMemoryStoreSemantics() throws {
        let store = InMemorySecretStore()
        let id = UUID()
        let p = SecretPayload(value: "v", protection: .useAppSetting, appSettings: ProtectionSettings())
        XCTAssertNil(try store.payload(for: id))
        try store.save(id: id, payload: p, label: "L")
        XCTAssertEqual(try store.payload(for: id), p)
        XCTAssertNil(try store.info(for: id)?.orphanedSince)
        let d = Date()
        try store.setOrphanedSince(d, for: id)
        XCTAssertEqual(try store.info(for: id)?.orphanedSince, d)
        try store.save(id: id, payload: p, label: "L2")
        XCTAssertEqual(try store.info(for: id)?.orphanedSince, d)
        XCTAssertEqual(try store.allItems().count, 1)
        try store.delete(id: id)
        XCTAssertNil(try store.info(for: id))
    }
}
