// macspansoTests/SecretEditorLogicTests.swift
import XCTest
@testable import macspanso

/// The editor's secret decisions (`SecretEditState`), independent of SwiftUI.
@MainActor
final class SecretEditorLogicTests: XCTestCase {
    private var store: InMemorySecretStore!
    private var access: SecretAccess!
    private let settings = ProtectionSettings(requireAuth: false, graceMinutes: 2)

    override func setUp() async throws {
        store = InMemorySecretStore()
        let settingsStore = InMemoryProtectionSettingsStore(loadResult: .loaded(settings))
        access = SecretAccess(store: store, settings: settingsStore, authenticator: FakeAuthenticator(),
                              grace: GraceWindow(), notifier: FakeNotifier(), focus: FakeFocus())
    }

    private func plainMatch() -> EspansoMatch {
        EspansoMatch(trigger: ":pw", replace: "hunter2")
    }

    /// A secret match whose Keychain item exists (when `stored`) with `override`.
    private func secretMatch(stored: Bool = true, override: ProtectionOverride = .useAppSetting) -> (EspansoMatch, UUID) {
        let id = UUID()
        if stored {
            store.items[id] = (SecretPayload(value: "hunter2", protection: override, appSettings: settings),
                               "macspanso: :pw", nil)
        }
        return (SecretReference.makeSecret(EspansoMatch(trigger: ":pw", replace: "x"), id: id), id)
    }

    // MARK: - Initial state

    func testInitialStateOfPlainMatch() {
        let s = SecretEditState.initial(for: plainMatch(), access: access)
        XCTAssertEqual(s, SecretEditState(isSecret: false, existingID: nil, newValue: nil,
                                          override: .useAppSetting, originalOverride: .useAppSetting,
                                          isMissingOnThisMac: false))
        XCTAssertFalse(s.isDirty)
    }

    func testInitialStateOfStoredSecretReadsOverride() {
        let (m, id) = secretMatch(override: .protected)
        let s = SecretEditState.initial(for: m, access: access)
        XCTAssertEqual(s, SecretEditState(isSecret: true, existingID: id, newValue: nil,
                                          override: .protected, originalOverride: .protected,
                                          isMissingOnThisMac: false))
        XCTAssertFalse(s.isDirty)
    }

    func testInitialStateOfSecretMissingOnThisMac() {
        let (m, id) = secretMatch(stored: false)
        let s = SecretEditState.initial(for: m, access: access)
        XCTAssertTrue(s.isSecret)
        XCTAssertEqual(s.existingID, id)
        XCTAssertTrue(s.isMissingOnThisMac)
        XCTAssertEqual(s.override, .useAppSetting)
        XCTAssertEqual(s.originalOverride, .useAppSetting)
    }

    func testInitialStateWithoutAccessIsNeverMissing() {
        let (m, id) = secretMatch(stored: false)
        let s = SecretEditState.initial(for: m, access: nil)
        XCTAssertTrue(s.isSecret)
        XCTAssertEqual(s.existingID, id)
        XCTAssertFalse(s.isMissingOnThisMac)
        XCTAssertEqual(s.override, .useAppSetting)
    }

    // MARK: - Save plans

    func testPlainMatchPlansPlainSave() {
        let s = SecretEditState.initial(for: plainMatch(), access: access)
        XCTAssertEqual(s.savePlan(draftReplace: "hunter2"), .plain)
    }

    func testTurningOnSeedsValueFromDraftAndPlansNewSecret() {
        var s = SecretEditState.initial(for: plainMatch(), access: access)
        s.turnOn(seed: "hunter2")
        XCTAssertTrue(s.isSecret)
        XCTAssertEqual(s.newValue, "hunter2")
        XCTAssertTrue(s.isDirty)
        guard case .writeSecret(_, let value, let overrideChanged) = s.savePlan(draftReplace: "hunter2") else {
            return XCTFail("expected writeSecret")
        }
        XCTAssertEqual(value, "hunter2")
        XCTAssertFalse(overrideChanged)
    }

    func testNewSecretGetsAFreshIDEachPlan() {
        var s = SecretEditState.initial(for: plainMatch(), access: access)
        s.turnOn(seed: "hunter2")
        guard case .writeSecret(let a, _, _) = s.savePlan(draftReplace: nil),
              case .writeSecret(let b, _, _) = s.savePlan(draftReplace: nil) else { return XCTFail() }
        XCTAssertNotEqual(a, b)
    }

    func testNewSecretWithoutTypedValueFallsBackToDraftReplace() {
        var s = SecretEditState.initial(for: plainMatch(), access: access)
        s.turnOn(seed: nil)
        guard case .writeSecret(_, let value, _) = s.savePlan(draftReplace: "typed") else { return XCTFail() }
        XCTAssertEqual(value, "typed")
    }

    func testTurningOnIgnoresSecretPlaceholderAsSeed() {
        var s = SecretEditState.initial(for: plainMatch(), access: access)
        s.turnOn(seed: SecretReference.placeholder)
        XCTAssertNil(s.newValue)
    }

    /// Review Focus 5: a label-only edit must not rewrite the Keychain value.
    func testExistingSecretLabelOnlyChangeWritesNoValue() {
        let (m, id) = secretMatch()
        let s = SecretEditState.initial(for: m, access: access)
        XCTAssertEqual(s.savePlan(draftReplace: SecretReference.placeholder),
                       .writeSecret(id: id, value: nil, overrideChanged: false))
    }

    func testExistingSecretWithNewValue() {
        let (m, id) = secretMatch()
        var s = SecretEditState.initial(for: m, access: access)
        s.newValue = "correct horse"
        XCTAssertTrue(s.isDirty)
        XCTAssertEqual(s.savePlan(draftReplace: SecretReference.placeholder),
                       .writeSecret(id: id, value: "correct horse", overrideChanged: false))
    }

    func testOverrideOnlyChangeIsDirtyAndPlansOverrideChange() {
        let (m, id) = secretMatch(override: .protected)
        var s = SecretEditState.initial(for: m, access: access)
        s.override = .notProtected
        XCTAssertTrue(s.isDirty)
        XCTAssertEqual(s.savePlan(draftReplace: nil), .writeSecret(id: id, value: nil, overrideChanged: true))
    }

    func testOverrideSetBackIsNotDirty() {
        let (m, _) = secretMatch(override: .protected)
        var s = SecretEditState.initial(for: m, access: access)
        s.override = .notProtected
        s.override = .protected
        XCTAssertFalse(s.isDirty)
    }

    /// A missing item is created by `store(value:override:)`; `setOverride` would throw `.missing`.
    func testMissingSecretNeverPlansOverrideChange() {
        let (m, id) = secretMatch(stored: false)
        var s = SecretEditState.initial(for: m, access: access)
        s.newValue = "again"
        s.override = .protected
        XCTAssertEqual(s.savePlan(draftReplace: nil), .writeSecret(id: id, value: "again", overrideChanged: false))
    }

    func testTurningOffExistingSecretPlansConvertToPlain() {
        let (m, id) = secretMatch()
        var s = SecretEditState.initial(for: m, access: access)
        XCTAssertTrue(s.turningOffNeedsAuthorization)
        _ = s.turnOff()
        XCTAssertFalse(s.isSecret)
        XCTAssertTrue(s.isDirty)
        XCTAssertEqual(s.savePlan(draftReplace: "hunter2"), .convertToPlain(id: id))
    }

    func testTurningOffUnsavedSecretReturnsTypedValueWithoutAuthorization() {
        var s = SecretEditState.initial(for: plainMatch(), access: access)
        s.turnOn(seed: "hunter2")
        s.newValue = "edited"
        XCTAssertFalse(s.turningOffNeedsAuthorization)
        XCTAssertEqual(s.turnOff(), "edited")
        XCTAssertNil(s.newValue)
        XCTAssertFalse(s.isDirty)
        XCTAssertEqual(s.savePlan(draftReplace: "edited"), .plain)
    }

    func testTurningOffMissingSecretNeedsNoAuthorization() {
        let (m, _) = secretMatch(stored: false)
        let s = SecretEditState.initial(for: m, access: access)
        XCTAssertFalse(s.turningOffNeedsAuthorization)
    }

    // MARK: - Validation

    func testNewSecretWithoutValueIsEmpty() {
        var s = SecretEditState.initial(for: plainMatch(), access: access)
        s.turnOn(seed: nil)
        XCTAssertEqual(s.validationError(isFormMatch: false), "Secret can't be empty")
        s.newValue = "x"
        XCTAssertNil(s.validationError(isFormMatch: false))
    }

    /// A match whose secret lives on another Mac can still be edited here (e.g. a trigger
    /// rename): the reference is kept and nothing is written to the Keychain.
    func testMissingSecretWithoutValueCanStillBeSaved() {
        let (m, id) = secretMatch(stored: false)
        let s = SecretEditState.initial(for: m, access: access)
        XCTAssertNil(s.validationError(isFormMatch: false))
        XCTAssertEqual(s.savePlan(draftReplace: m.replace), .writeSecret(id: id, value: nil, overrideChanged: false))
    }

    /// Both value fields (masked and revealed) go through `setTypedValue`: emptying the field
    /// means "keep what's stored", whichever field was used.
    func testClearingTypedValueKeepsStoredValue() {
        let (m, id) = secretMatch()
        var s = SecretEditState.initial(for: m, access: access)
        s.setTypedValue("abc")
        XCTAssertEqual(s.newValue, "abc")
        s.setTypedValue("")
        XCTAssertNil(s.newValue)
        XCTAssertEqual(s.savePlan(draftReplace: m.replace), .writeSecret(id: id, value: nil, overrideChanged: false))
    }

    /// A secret not on this Mac has no item to hold an override until a value is entered, so
    /// clearing the value also drops a picker change rather than leaving it shown but unsaved.
    func testClearingValueOnMissingSecretResetsOverride() {
        let (m, _) = secretMatch(stored: false)
        var s = SecretEditState.initial(for: m, access: access)
        s.setTypedValue("x")
        s.override = .protected
        s.setTypedValue("")
        XCTAssertEqual(s.override, s.originalOverride)
        XCTAssertFalse(s.isDirty)
    }

    func testMissingSecretSavedWithoutValueWritesNothing() async {
        let (m, id) = secretMatch(stored: false)
        let s = SecretEditState.initial(for: m, access: access)
        let error = await s.writeKeychain(id: id, value: nil, overrideChanged: false, label: "macspanso: :renamed",
                                          access: access)
        XCTAssertNil(error)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testMissingSecretWithEmptyTypedValueIsEmpty() {
        let (m, _) = secretMatch(stored: false)
        var s = SecretEditState.initial(for: m, access: access)
        s.newValue = ""
        XCTAssertEqual(s.validationError(isFormMatch: false), "Secret can't be empty")
    }

    func testStoredSecretWithoutNewValueIsValid() {
        let (m, _) = secretMatch()
        let s = SecretEditState.initial(for: m, access: access)
        XCTAssertNil(s.validationError(isFormMatch: false))
    }

    func testClearedValueOnStoredSecretIsEmpty() {
        let (m, _) = secretMatch()
        var s = SecretEditState.initial(for: m, access: access)
        s.newValue = ""
        XCTAssertEqual(s.validationError(isFormMatch: false), "Secret can't be empty")
    }

    func testFormMatchesCantBeSecret() {
        var s = SecretEditState.initial(for: plainMatch(), access: access)
        s.turnOn(seed: "x")
        XCTAssertEqual(s.validationError(isFormMatch: true), "Form matches can't be secret")
    }

    func testPlainMatchHasNoSecretError() {
        let s = SecretEditState.initial(for: plainMatch(), access: access)
        XCTAssertNil(s.validationError(isFormMatch: true))
    }

    /// Ruling 4: the validator sees the secret shape, so an empty or `{{var}}`-laden
    /// replacement doesn't block a secret.
    func testValidationTargetIsTheSecretShape() {
        var draft = EspansoMatch(trigger: ":pw", replace: nil)
        var s = SecretEditState.initial(for: draft, access: access)
        XCTAssertEqual(s.validationTarget(for: draft), draft)
        s.turnOn(seed: nil)
        XCTAssertEqual(MatchValidator.validate(s.validationTarget(for: draft), existingMatches: []), [])
        draft.replace = "{{undeclared}}"
        XCTAssertEqual(MatchValidator.validate(s.validationTarget(for: draft), existingMatches: []), [])
        XCTAssertTrue(s.validationTarget(for: draft).isSecret)
    }

    func testValidationTargetUsesExistingID() {
        let (m, id) = secretMatch()
        let s = SecretEditState.initial(for: m, access: access)
        XCTAssertEqual(s.validationTarget(for: m).secretID, id)
    }

    // MARK: - Keychain half of a save (ruling 3)

    private func makeAccess(auth: FakeAuthenticator, settings: ProtectionSettings) -> SecretAccess {
        SecretAccess(store: store, settings: InMemoryProtectionSettingsStore(loadResult: .loaded(settings)),
                     authenticator: auth, grace: GraceWindow(), notifier: FakeNotifier(), focus: FakeFocus())
    }

    func testLabelOnlySaveTouchesNothingAndNeedsNoAccess() async {
        let (m, id) = secretMatch()
        let s = SecretEditState.initial(for: m, access: access)
        let error = await s.writeKeychain(id: id, value: nil, overrideChanged: false, label: "macspanso: :new", access: nil)
        XCTAssertNil(error)
        XCTAssertEqual(store.items[id]?.label, "macspanso: :pw")
    }

    /// F-3: a trigger rename on an existing secret updates the Keychain label, without a prompt.
    func testTriggerRenameRelabelsExistingSecret() async {
        let auth = FakeAuthenticator()
        let gated = makeAccess(auth: auth, settings: ProtectionSettings(requireAuth: true, graceMinutes: 0))
        let (m, id) = secretMatch(override: .protected)
        let s = SecretEditState.initial(for: m, access: gated)
        let error = await s.writeKeychain(id: id, value: nil, overrideChanged: false, label: "macspanso: :new",
                                          access: gated)
        XCTAssertNil(error)
        XCTAssertEqual(store.items[id]?.label, "macspanso: :new")
        XCTAssertEqual(store.items[id]?.payload?.value, "hunter2")
        XCTAssertEqual(auth.calls, 0)
    }

    func testUnchangedTriggerDoesNotRelabel() async {
        let (m, id) = secretMatch()
        let s = SecretEditState.initial(for: m, access: access)
        let error = await s.writeKeychain(id: id, value: nil, overrideChanged: false, label: "macspanso: :pw",
                                          access: access)
        XCTAssertNil(error)
        XCTAssertEqual(store.setLabelCalls, 0)
    }

    func testOverrideChangeWithRenameRelabels() async {
        let (m, id) = secretMatch(override: .useAppSetting)
        var s = SecretEditState.initial(for: m, access: access)
        s.override = .protected
        guard case .writeSecret(_, let value, let changed) = s.savePlan(draftReplace: nil) else { return XCTFail() }
        let error = await s.writeKeychain(id: id, value: value, overrideChanged: changed, label: "macspanso: :new",
                                          access: access)
        XCTAssertNil(error)
        XCTAssertEqual(store.items[id]?.payload?.protection, .protected)
        XCTAssertEqual(store.items[id]?.label, "macspanso: :new")
    }

    func testRenamedSecretMissingOnThisMacSavesWithoutError() async {
        let (m, id) = secretMatch(stored: false)
        var s = SecretEditState.initial(for: m, access: access)
        s.newValue = "fresh"
        let error = await s.writeKeychain(id: id, value: "fresh", overrideChanged: false, label: "macspanso: :new",
                                          access: access)
        XCTAssertNil(error)
        XCTAssertEqual(store.items[id]?.label, "macspanso: :new")
    }

    func testNewSecretIsStoredWithOverrideAndLabel() async {
        var s = SecretEditState.initial(for: plainMatch(), access: access)
        s.turnOn(seed: "hunter2")
        s.override = .protected
        let id = UUID()
        let error = await s.writeKeychain(id: id, value: "hunter2", overrideChanged: false, label: "macspanso: :pw",
                                          access: access)
        XCTAssertNil(error)
        XCTAssertEqual(store.items[id]?.payload?.value, "hunter2")
        XCTAssertEqual(store.items[id]?.payload?.protection, .protected)
        XCTAssertEqual(store.items[id]?.label, "macspanso: :pw")
    }

    /// `store(value:)` refuses a weaker override, so `setOverride` must run first.
    func testOverrideDowngradeWithNewValueAuthenticatesThenStores() async {
        let auth = FakeAuthenticator()
        let gated = makeAccess(auth: auth, settings: settings)
        let (m, id) = secretMatch(override: .protected)
        var s = SecretEditState.initial(for: m, access: gated)
        s.override = .notProtected
        s.newValue = "new"
        guard case .writeSecret(_, let value, let changed) = s.savePlan(draftReplace: nil) else { return XCTFail() }
        let error = await s.writeKeychain(id: id, value: value, overrideChanged: changed, label: "macspanso: :pw",
                                          access: gated)
        XCTAssertNil(error)
        XCTAssertEqual(auth.calls, 1)
        XCTAssertEqual(store.items[id]?.payload?.protection, .notProtected)
        XCTAssertEqual(store.items[id]?.payload?.value, "new")
    }

    func testRefusedOverrideDowngradeWritesNothing() async {
        let auth = FakeAuthenticator()
        auth.result = false
        let gated = makeAccess(auth: auth, settings: settings)
        let (m, id) = secretMatch(override: .protected)
        var s = SecretEditState.initial(for: m, access: gated)
        s.override = .notProtected
        s.newValue = "new"
        let error = await s.writeKeychain(id: id, value: "new", overrideChanged: true, label: "macspanso: :pw",
                                          access: gated)
        XCTAssertEqual(error, "Not saved — authentication was cancelled")
        XCTAssertEqual(store.items[id]?.payload?.protection, .protected)
        XCTAssertEqual(store.items[id]?.payload?.value, "hunter2")
    }

    func testWritingWithoutAccessFails() async {
        var s = SecretEditState.initial(for: plainMatch(), access: nil)
        s.turnOn(seed: "hunter2")
        let error = await s.writeKeychain(id: UUID(), value: "hunter2", overrideChanged: false, label: "x", access: nil)
        XCTAssertNotNil(error)
        XCTAssertFalse(error?.contains("hunter2") ?? true)
    }

    // MARK: - Misc

    func testKeychainLabelUsesPrimaryTrigger() {
        XCTAssertEqual(SecretEditState.keychainLabel(for: EspansoMatch(triggers: [":a", ":b"])), "macspanso: :a")
    }

    /// Ruling 8: only converting an existing plain match shows the older-copies notice.
    func testOlderCopiesNoticeOnlyForConvertedExistingMatch() {
        var plain = SecretEditState.initial(for: plainMatch(), access: access)
        XCTAssertFalse(plain.showsOlderCopiesNotice(isNewMatch: false))
        plain.turnOn(seed: "x")
        XCTAssertTrue(plain.showsOlderCopiesNotice(isNewMatch: false))
        XCTAssertFalse(plain.showsOlderCopiesNotice(isNewMatch: true))
        let (m, _) = secretMatch()
        XCTAssertFalse(SecretEditState.initial(for: m, access: access).showsOlderCopiesNotice(isNewMatch: false))
    }

    // MARK: - Shared ids (M-1)

    func testConvertToPlainKeepsItemStillReferencedByAnotherMatch() {
        let id = UUID()
        let other = SecretReference.makeSecret(EspansoMatch(trigger: ":copy", replace: "x"), id: id)
        let converted = SecretReference.makePlain(
            SecretReference.makeSecret(EspansoMatch(trigger: ":pw", replace: "x"), id: id), value: "hunter2")
        XCTAssertFalse(SecretEditState.shouldDeleteAfterConvertingToPlain(id, remaining: [converted, other]))
        XCTAssertTrue(SecretEditState.shouldDeleteAfterConvertingToPlain(id, remaining: [converted]))
        let unrelated = SecretReference.makeSecret(EspansoMatch(trigger: ":u", replace: "x"), id: UUID())
        XCTAssertTrue(SecretEditState.shouldDeleteAfterConvertingToPlain(id, remaining: [converted, unrelated]))
    }

    // MARK: - Unreadable Keychain (M-2)

    func testKeychainReadErrorIsUnreadableNotMissing() {
        let (m, id) = secretMatch(override: .protected)
        store.payloadReadError = KeychainError(status: -25308)
        let s = SecretEditState.initial(for: m, access: access)
        XCTAssertTrue(s.isSecret)
        XCTAssertEqual(s.existingID, id)
        XCTAssertTrue(s.isUnreadable)
        XCTAssertFalse(s.isMissingOnThisMac)
        XCTAssertFalse(s.canTurnOff)
        XCTAssertFalse(s.isDirty)
        // Other edits (e.g. the trigger) can still be saved; nothing is written to the Keychain.
        XCTAssertNil(s.validationError(isFormMatch: false))
        XCTAssertEqual(s.savePlan(draftReplace: nil), .writeSecret(id: id, value: nil, overrideChanged: false))
    }

    func testReadableSecretCanTurnOff() {
        let (m, _) = secretMatch()
        let s = SecretEditState.initial(for: m, access: access)
        XCTAssertFalse(s.isUnreadable)
        XCTAssertTrue(s.canTurnOff)
        let (missing, _) = secretMatch(stored: false)
        XCTAssertTrue(SecretEditState.initial(for: missing, access: access).canTurnOff)
    }

    // MARK: - Variables notice (F-2)

    private static let variablesNotice =
        "Variables aren't expanded in a secret — this text is stored as-is and the match's variables will be removed."

    func testVariablesNoticeWhenConvertingReplacementWithPlaceholder() {
        let m = EspansoMatch(trigger: ":pw", replace: "pw-{{date}}")
        var s = SecretEditState.initial(for: m, access: access)
        XCTAssertNil(s.variablesNotice(for: m))
        s.turnOn(seed: m.replace)
        XCTAssertEqual(s.variablesNotice(for: m), Self.variablesNotice)
    }

    func testVariablesNoticeWhenConvertingMatchWithVars() {
        let m = EspansoMatch(trigger: ":pw", replace: "plain",
                             vars: [EspansoVar(name: "d", type: .date, params: ["format": .string("%Y")])])
        var s = SecretEditState.initial(for: m, access: access)
        s.turnOn(seed: m.replace)
        XCTAssertEqual(s.variablesNotice(for: m), Self.variablesNotice)
    }

    func testNoVariablesNoticeForPlainTextOrExistingSecret() {
        let m = plainMatch()
        var s = SecretEditState.initial(for: m, access: access)
        s.turnOn(seed: m.replace)
        XCTAssertNil(s.variablesNotice(for: m))
        // An existing secret's draft carries the reference var; that's not the user's variable.
        let (secret, _) = secretMatch()
        XCTAssertNil(SecretEditState.initial(for: secret, access: access).variablesNotice(for: secret))
    }

    func testVariablesNoticeFollowsTypedValue() {
        let m = plainMatch()
        var s = SecretEditState.initial(for: m, access: access)
        s.turnOn(seed: m.replace)
        s.newValue = "a {{b}}"
        XCTAssertEqual(s.variablesNotice(for: m), Self.variablesNotice)
    }

    func testDescriptionsNeverContainTheValue() {
        var s = SecretEditState.initial(for: plainMatch(), access: access)
        s.turnOn(seed: "hunter2")
        XCTAssertFalse(String(describing: s).contains("hunter2"))
        XCTAssertFalse(String(describing: s.savePlan(draftReplace: nil)).contains("hunter2"))
    }
}
