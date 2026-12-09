// macspansoTests/MenuSecretSettingsTests.swift
import XCTest
@testable import macspanso

final class MenuSecretSettingsTests: XCTestCase {
    func testRequireAuthItemTitleAndCheckedState() {
        let off = SecretMenuModel.requireAuthItem(for: ProtectionSettings(requireAuth: false, graceMinutes: 5))
        XCTAssertEqual(off.title, "Require Touch ID for Secrets")
        XCTAssertFalse(off.isChecked)
        XCTAssertEqual(off.applying, ProtectionSettings(requireAuth: true, graceMinutes: 5))

        let on = SecretMenuModel.requireAuthItem(for: ProtectionSettings(requireAuth: true, graceMinutes: 5))
        XCTAssertTrue(on.isChecked)
        XCTAssertEqual(on.applying, ProtectionSettings(requireAuth: false, graceMinutes: 5))
    }

    func testGraceItemTitlesMatchChoices() {
        let items = SecretMenuModel.graceItems(for: ProtectionSettings())
        XCTAssertEqual(items.map(\.title), ["None", "1 minute", "2 minutes", "5 minutes", "15 minutes"])
    }

    func testExactlyTheCurrentGraceIsChecked() {
        for current in ProtectionSettings.graceChoices {
            let items = SecretMenuModel.graceItems(for: ProtectionSettings(requireAuth: true, graceMinutes: current))
            XCTAssertEqual(items.filter(\.isChecked).count, 1)
            XCTAssertEqual(items.first(where: \.isChecked)?.applying.graceMinutes, current)
        }
    }

    func testGraceItemKeepsRequireAuth() {
        let items = SecretMenuModel.graceItems(for: ProtectionSettings(requireAuth: true, graceMinutes: 2))
        XCTAssertTrue(items.allSatisfy { $0.applying.requireAuth })
        XCTAssertEqual(items.map(\.applying.graceMinutes), ProtectionSettings.graceChoices)
    }

    func testNoGraceItemCheckedForUnlistedValue() {
        let items = SecretMenuModel.graceItems(for: ProtectionSettings(requireAuth: false, graceMinutes: 7))
        XCTAssertTrue(items.allSatisfy { !$0.isChecked })
    }

    // MARK: - Diagnostics helpers

    func testSummaryCounts() {
        let items = [
            SecretItemInfo(id: UUID(), label: "macspanso: a", orphanedSince: nil),
            SecretItemInfo(id: UUID(), label: "macspanso: b", orphanedSince: Date()),
            SecretItemInfo(id: UUID(), label: "macspanso: c", orphanedSince: Date()),
        ]
        XCTAssertEqual(SecretDiagnostics.summary(items), "Secrets: 3 stored, 2 orphaned")
        XCTAssertEqual(SecretDiagnostics.summary([]), "Secrets: 0 stored, 0 orphaned")
    }

    func testSummaryNeverContainsLabels() {
        let items = [SecretItemInfo(id: UUID(), label: "macspanso: :pw", orphanedSince: Date())]
        XCTAssertFalse(SecretDiagnostics.summary(items).contains(":pw"))
    }

    func testOrphanRowsFilterSortAndStripPrefix() {
        let old = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 2_000)
        let items = [
            SecretItemInfo(id: UUID(), label: "macspanso: :live", orphanedSince: nil),
            SecretItemInfo(id: UUID(), label: "macspanso: :b", orphanedSince: newer),
            SecretItemInfo(id: UUID(), label: "other", orphanedSince: old),
        ]
        let rows = SecretDiagnostics.orphanRows(items, referenced: [])
        XCTAssertEqual(rows.map(\.trigger), ["other", ":b"])
        XCTAssertEqual(rows.map(\.orphanedSince), [old, newer])
    }

    /// M-3: a stale orphan mark (reconcile was skipped) on an id the YAML still uses isn't listed,
    /// so it can't be deleted from Diagnostics.
    func testOrphanRowsExcludeIDsStillReferenced() {
        let stale = UUID()
        let real = UUID()
        let items = [
            SecretItemInfo(id: stale, label: "macspanso: :stale", orphanedSince: Date(timeIntervalSince1970: 1)),
            SecretItemInfo(id: real, label: "macspanso: :gone", orphanedSince: Date(timeIntervalSince1970: 2)),
        ]
        let matches = [SecretReference.makeSecret(EspansoMatch(trigger: ":stale", replace: "x"), id: stale),
                       EspansoMatch(trigger: ":plain", replace: "y")]
        let rows = SecretDiagnostics.orphanRows(items, referenced: SecretDiagnostics.referencedIDs(in: matches))
        XCTAssertEqual(rows.map(\.id), [real])
    }
}
