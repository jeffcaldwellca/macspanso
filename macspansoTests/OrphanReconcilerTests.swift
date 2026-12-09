// macspansoTests/OrphanReconcilerTests.swift
import XCTest
@testable import macspanso

final class OrphanReconcilerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let payload = SecretPayload(value: "v", protection: .useAppSetting, appSettings: ProtectionSettings())

    private func store(orphanedSince: Date?) -> (InMemorySecretStore, UUID) {
        let s = InMemorySecretStore()
        let id = UUID()
        s.items[id] = (payload, "l", orphanedSince)
        return (s, id)
    }

    func testUnreferencedItemIsMarked() throws {
        let (s, id) = store(orphanedSince: nil)
        try OrphanReconciler.reconcile(referenced: [], store: s, now: now)
        XCTAssertEqual(s.items[id]?.orphanedSince, now)
    }

    func testReferencedOrphanIsCleared() throws {
        let (s, id) = store(orphanedSince: now.addingTimeInterval(-100))
        try OrphanReconciler.reconcile(referenced: [id], store: s, now: now)
        XCTAssertNotNil(s.items[id])
        XCTAssertNil(s.items[id]?.orphanedSince)
    }

    func testPurgedAtExactlyThirtyDays() throws {
        let (s, id) = store(orphanedSince: now.addingTimeInterval(-OrphanReconciler.retention))
        try OrphanReconciler.reconcile(referenced: [], store: s, now: now)
        XCTAssertNil(s.items[id])
    }

    func testKeptAtTwentyNineDays() throws {
        let since = now.addingTimeInterval(-29 * 24 * 3600)
        let (s, id) = store(orphanedSince: since)
        try OrphanReconciler.reconcile(referenced: [], store: s, now: now)
        XCTAssertEqual(s.items[id]?.orphanedSince, since)
    }

    func testReferencedHealthyItemUntouched() throws {
        let (s, id) = store(orphanedSince: nil)
        try OrphanReconciler.reconcile(referenced: [id], store: s, now: now)
        XCTAssertNil(s.items[id]?.orphanedSince)
    }
}
