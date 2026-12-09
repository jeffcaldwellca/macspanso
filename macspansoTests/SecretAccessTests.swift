import XCTest
@testable import macspanso

@MainActor
final class FakeAuthenticator: Authenticator {
    var result = true
    /// When true, calls suspend until `release(_:)`.
    var suspend = false
    private(set) var reasons: [String] = []
    private var pending: [CheckedContinuation<Bool, Never>] = []

    var calls: Int { reasons.count }
    var pendingCount: Int { pending.count }

    func authenticate(reason: String) async -> Bool {
        reasons.append(reason)
        if suspend {
            return await withCheckedContinuation { pending.append($0) }
        }
        return result
    }

    func release(_ result: Bool) {
        let waiting = pending
        pending = []
        waiting.forEach { $0.resume(returning: result) }
    }
}

final class FakeNotifier: SecretNotifying {
    private(set) var messages: [String] = []
    func notify(_ message: String) { messages.append(message) }
}

@MainActor
final class FakeFocus: FocusRestoring {
    private(set) var captures = 0
    private(set) var restores = 0
    func captureFrontmost() -> () -> Void {
        captures += 1
        return { [weak self] in self?.restores += 1 }
    }
}

@MainActor
final class SecretAccessTests: XCTestCase {
    private var store: InMemorySecretStore!
    private var settingsStore: InMemoryProtectionSettingsStore!
    private var auth: FakeAuthenticator!
    private var clock: TestClock!
    private var grace: GraceWindow!
    private var notifier: FakeNotifier!
    private var focus: FakeFocus!
    private var access: SecretAccess!

    private let on = ProtectionSettings(requireAuth: true, graceMinutes: 2)
    private let off = ProtectionSettings(requireAuth: false, graceMinutes: 2)

    override func setUp() async throws {
        store = InMemorySecretStore()
        settingsStore = InMemoryProtectionSettingsStore(loadResult: .missing)
        auth = FakeAuthenticator()
        clock = TestClock()
        let clock = self.clock!
        grace = GraceWindow(now: { clock.now })
        notifier = FakeNotifier()
        focus = FakeFocus()
        access = SecretAccess(store: store, settings: settingsStore, authenticator: auth,
                              grace: grace, notifier: notifier, focus: focus)
    }

    override func tearDown() async throws {
        SecretAccess.retypeAfterPrompt = false
    }

    /// Seeds a secret directly in the fake store (as if written earlier) and the settings item.
    @discardableResult
    private func seed(_ value: String = "hunter2", trigger: String = ":pw",
                      override: ProtectionOverride = .useAppSetting,
                      settings: ProtectionSettings) -> UUID {
        let id = UUID()
        store.items[id] = (SecretPayload(value: value, protection: override, appSettings: settings),
                           "macspanso: \(trigger)", nil)
        settingsStore.loadResult = .loaded(settings)
        return id
    }

    // MARK: - Expansion gate

    func testUnprotectedReturnsValueWithoutPrompt() async {
        let id = seed(settings: off)
        let r = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(r, .value("hunter2"))
        XCTAssertEqual(auth.calls, 0)
    }

    func testProtectedPromptsOnceThenGraceCoversSecondCall() async {
        let id = seed(settings: on)
        let first = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(first, .value("hunter2"))
        XCTAssertEqual(auth.calls, 1)
        clock.advance(60)
        let second = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(second, .value("hunter2"))
        XCTAssertEqual(auth.calls, 1)
    }

    func testPromptsAgainAfterGraceExpires() async {
        let id = seed(settings: on)
        _ = await access.value(for: id, purpose: .expand)
        clock.advance(121)
        let r = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(r, .value("hunter2"))
        XCTAssertEqual(auth.calls, 2)
    }

    func testZeroGracePromptsEveryTime() async {
        let id = seed(settings: ProtectionSettings(requireAuth: true, graceMinutes: 0))
        _ = await access.value(for: id, purpose: .expand)
        _ = await access.value(for: id, purpose: .expand)
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.calls, 3)
    }

    func testPerMatchProtectedOverridesAppSettingOff() async {
        let id = seed(override: .protected, settings: off)
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.calls, 1)
    }

    func testPerMatchNotProtectedOverridesAppSettingOn() async {
        let id = seed(override: .notProtected, settings: on)
        let r = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(r, .value("hunter2"))
        XCTAssertEqual(auth.calls, 0)
    }

    func testRefusedAuthReturnsDeniedAndDoesNotOpenGrace() async {
        let id = seed(settings: on)
        auth.result = false
        let r = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(r, .failure(.denied))
        XCTAssertFalse(grace.isOpen(minutes: 2))
        auth.result = true
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.calls, 2)
    }

    func testReasonsUseTriggerFromKeychainLabel() async {
        let id = seed(trigger: ":vpnpw", settings: ProtectionSettings(requireAuth: true, graceMinutes: 0))
        _ = await access.value(for: id, purpose: .expand)
        _ = await access.value(for: id, purpose: .reveal)
        XCTAssertEqual(auth.reasons, ["Expand secret :vpnpw", "Reveal secret"])
    }

    func testUnknownIDReturnsMissingAndNotifiesWithoutValue() async {
        seed(settings: on)
        let r = await access.value(for: UUID(), purpose: .expand)
        XCTAssertEqual(r, .failure(.missing))
        XCTAssertEqual(notifier.messages.count, 1)
        XCTAssertFalse(notifier.messages[0].contains("hunter2"))
        XCTAssertEqual(auth.calls, 0)
    }

    func testUnknownIDUsesTriggerLookupForNotification() async {
        access.triggerLookup = { _ in ":fromyaml" }
        _ = await access.value(for: UUID(), purpose: .expand)
        XCTAssertEqual(notifier.messages, ["Secret for :fromyaml isn't set on this Mac"])
    }

    func testUndecodablePayloadIsMissingAndNamesTriggerFromLabel() async {
        let id = seed(trigger: ":vpnpw", settings: on)
        store.items[id]?.payload = nil
        let r = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(r, .failure(.missing))
        XCTAssertEqual(notifier.messages, ["Secret for :vpnpw isn't set on this Mac"])
        XCTAssertEqual(auth.calls, 0)
    }

    func testRetypeAfterPromptThenValueWithinGrace() async {
        SecretAccess.retypeAfterPrompt = true
        let id = seed(trigger: ":pw", settings: on)
        let first = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(first, .failure(.retype))
        XCTAssertEqual(notifier.messages, ["Authenticated — type :pw again"])
        let second = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(second, .value("hunter2"))
        XCTAssertEqual(auth.calls, 1)
        XCTAssertEqual(focus.restores, 0)
    }

    func testRetypeDoesNotApplyToReveal() async {
        SecretAccess.retypeAfterPrompt = true
        let id = seed(settings: on)
        let r = await access.value(for: id, purpose: .reveal)
        XCTAssertEqual(r, .value("hunter2"))
    }

    func testGraceClearedBySimulatedLockPromptsAgain() async {
        let id = seed(settings: on)
        _ = await access.value(for: id, purpose: .expand)
        grace.clear()
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.calls, 2)
    }

    // MARK: - Focus restore

    func testExpandPromptRestoresFocusAfterSuccess() async {
        let id = seed(settings: on)
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(focus.captures, 1)
        XCTAssertEqual(focus.restores, 1)
    }

    func testNoFocusRestoreWhenDeniedUnprotectedOrReveal() async {
        let protectedID = seed(settings: ProtectionSettings(requireAuth: true, graceMinutes: 0))
        auth.result = false
        _ = await access.value(for: protectedID, purpose: .expand)
        auth.result = true
        _ = await access.value(for: protectedID, purpose: .reveal)
        let plain = seed(override: .notProtected, settings: ProtectionSettings(requireAuth: true, graceMinutes: 0))
        _ = await access.value(for: plain, purpose: .expand)
        XCTAssertEqual(focus.restores, 0)
    }

    // MARK: - Coalescing

    func testConcurrentProtectedRequestsShareOnePrompt() async {
        let id = seed(settings: ProtectionSettings(requireAuth: true, graceMinutes: 0))
        auth.suspend = true
        let access = self.access!
        let t1 = Task { await access.value(for: id, purpose: .expand) }
        let t2 = Task { await access.value(for: id, purpose: .expand) }
        while auth.pendingCount == 0 { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(auth.calls, 1)
        auth.release(true)
        let r1 = await t1.value
        let r2 = await t2.value
        XCTAssertEqual(r1, .value("hunter2"))
        XCTAssertEqual(r2, .value("hunter2"))
        XCTAssertEqual(auth.calls, 1)
        // The prompt is over: a new request (grace 0) prompts again.
        auth.suspend = false
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.calls, 2)
    }

    func testConcurrentRequestsShareRefusal() async {
        let id = seed(settings: ProtectionSettings(requireAuth: true, graceMinutes: 0))
        auth.suspend = true
        let access = self.access!
        let t1 = Task { await access.value(for: id, purpose: .expand) }
        let t2 = Task { await access.value(for: id, purpose: .expand) }
        while auth.pendingCount == 0 { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        auth.release(false)
        let r1 = await t1.value
        let r2 = await t2.value
        XCTAssertEqual(r1, .failure(.denied))
        XCTAssertEqual(r2, .failure(.denied))
        XCTAssertEqual(auth.calls, 1)
    }

    /// Yields until the fake has been called `calls` times and a prompt is suspended.
    private func waitForPrompt(calls: Int) async {
        var spins = 0
        while !(auth.calls == calls && auth.pendingCount == 1) && spins < 10_000 {
            await Task.yield()
            spins += 1
        }
        for _ in 0..<50 { await Task.yield() }
    }

    func testDifferentSecretDoesNotRideOnAnotherPromptWithZeroGrace() async {
        let zero = ProtectionSettings(requireAuth: true, graceMinutes: 0)
        let a = seed("valueA", trigger: ":a", settings: zero)
        let b = seed("valueB", trigger: ":b", settings: zero)
        auth.suspend = true
        let access = self.access!
        let ta = Task { await access.value(for: a, purpose: .expand) }
        let tb = Task { await access.value(for: b, purpose: .expand) }
        await waitForPrompt(calls: 1)
        XCTAssertEqual(auth.calls, 1, "one prompt on screen at a time")
        auth.release(true)
        let ra = await ta.value
        XCTAssertEqual(ra, .value("valueA"))
        await waitForPrompt(calls: 2)
        XCTAssertEqual(auth.reasons, ["Expand secret :a", "Expand secret :b"])
        auth.release(false)
        let rb = await tb.value
        XCTAssertEqual(rb, .failure(.denied))
    }

    func testDifferentSecretsShareGraceOpenedByOnePrompt() async {
        let a = seed("valueA", trigger: ":a", settings: on)
        let b = seed("valueB", trigger: ":b", settings: on)
        auth.suspend = true
        let access = self.access!
        let ta = Task { await access.value(for: a, purpose: .expand) }
        let tb = Task { await access.value(for: b, purpose: .expand) }
        await waitForPrompt(calls: 1)
        auth.release(true)
        let ra = await ta.value
        let rb = await tb.value
        XCTAssertEqual(ra, .value("valueA"))
        XCTAssertEqual(rb, .value("valueB"))
        XCTAssertEqual(auth.calls, 1)
    }

    func testRevealDoesNotRideOnExpandPromptWithZeroGrace() async {
        let id = seed(settings: ProtectionSettings(requireAuth: true, graceMinutes: 0))
        auth.suspend = true
        let access = self.access!
        let te = Task { await access.value(for: id, purpose: .expand) }
        let tr = Task { await access.value(for: id, purpose: .reveal) }
        await waitForPrompt(calls: 1)
        auth.release(true)
        let re = await te.value
        XCTAssertEqual(re, .value("hunter2"))
        await waitForPrompt(calls: 2)
        auth.release(true)
        let rr = await tr.value
        XCTAssertEqual(rr, .value("hunter2"))
        XCTAssertEqual(auth.reasons, ["Expand secret :pw", "Reveal secret"])
    }

    func testRetypeWithZeroGraceExpandsOnceAfterPrompt() async {
        SecretAccess.retypeAfterPrompt = true
        let id = seed(settings: ProtectionSettings(requireAuth: true, graceMinutes: 0))
        let first = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(first, .failure(.retype))
        XCTAssertEqual(auth.calls, 1)
        clock.advance(30)
        let second = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(second, .value("hunter2"))
        XCTAssertEqual(auth.calls, 1)
        let third = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(third, .failure(.retype))
        XCTAssertEqual(auth.calls, 2)
    }

    func testRetypePassIsPerSecretAndNotForReveal() async {
        SecretAccess.retypeAfterPrompt = true
        let zero = ProtectionSettings(requireAuth: true, graceMinutes: 0)
        let a = seed("valueA", trigger: ":a", settings: zero)
        let b = seed("valueB", trigger: ":b", settings: zero)
        _ = await access.value(for: a, purpose: .expand)
        _ = await access.value(for: b, purpose: .reveal)
        XCTAssertEqual(auth.calls, 2, "a's pass doesn't cover b")
        _ = await access.value(for: a, purpose: .reveal)
        XCTAssertEqual(auth.calls, 3, "the pass is for expansion only")
    }

    func testRetypePassExpiresAndIsClearedByLock() async {
        SecretAccess.retypeAfterPrompt = true
        let id = seed(settings: ProtectionSettings(requireAuth: true, graceMinutes: 0))
        _ = await access.value(for: id, purpose: .expand)
        clock.advance(61)
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.calls, 2, "expired after 60 s")
        grace.clear()
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.calls, 3, "cleared by lock/sleep")
    }

    // MARK: - Tamper resistance

    func testOverwrittenSettingsItemCannotDowngrade() async {
        let id = seed(settings: on)
        settingsStore.loadResult = .loaded(off)
        let r = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(r, .value("hunter2"))
        XCTAssertEqual(auth.calls, 1)
    }

    func testDeletedSettingsItemCannotDowngrade() async {
        let id = seed(settings: on)
        settingsStore.loadResult = .missing
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.calls, 1)
    }

    func testLengthenedGraceInSettingsItemIsIgnored() async {
        let id = seed(settings: ProtectionSettings(requireAuth: true, graceMinutes: 0))
        settingsStore.loadResult = .loaded(ProtectionSettings(requireAuth: true, graceMinutes: 15))
        _ = await access.value(for: id, purpose: .expand)
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.calls, 2)
    }

    func testAnotherPayloadCopyRequiringAuthProtectsAppSettingSecret() async {
        let id = seed(settings: off)
        let other = UUID()
        store.items[other] = (SecretPayload(value: "x", protection: .notProtected, appSettings: on), "macspanso: :o", nil)
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.calls, 1)
    }

    func testUnreadableSettingsItemProtectsEverySecret() async {
        let id = seed(override: .notProtected, settings: off)
        settingsStore.loadResult = .unreadable
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.calls, 1)
    }

    // MARK: - Settings changes

    func testSettingsReflectStrictestEffective() {
        seed(settings: on)
        settingsStore.loadResult = .loaded(off)
        XCTAssertEqual(access.settings, on)
    }

    func testTurningRequireAuthOffPromptsEvenWithGraceOpen() async throws {
        let id = seed(settings: on)
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertTrue(grace.isOpen(minutes: 2))
        try await access.updateSettings(off)
        XCTAssertEqual(auth.calls, 2)
        XCTAssertEqual(settingsStore.loadResult, .loaded(off))
        XCTAssertEqual(store.items[id]?.payload?.appSettings, off)
        XCTAssertEqual(access.settings, off)
    }

    func testRefusedSettingsDowngradeChangesNothing() async {
        let id = seed(settings: on)
        auth.result = false
        do {
            try await access.updateSettings(off)
            XCTFail("expected CancellationError")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(settingsStore.loadResult, .loaded(on))
        XCTAssertTrue(settingsStore.saved.isEmpty)
        XCTAssertEqual(store.items[id]?.payload?.appSettings, on)
    }

    func testLengtheningGraceIsADowngrade() async throws {
        seed(settings: on)
        try await access.updateSettings(ProtectionSettings(requireAuth: true, graceMinutes: 15))
        XCTAssertEqual(auth.calls, 1)
    }

    func testTurningRequireAuthOnDoesNotPromptAndRewritesEveryPayload() async throws {
        let a = seed(settings: off)
        let b = seed("other", trigger: ":b", settings: off)
        try await access.updateSettings(on)
        XCTAssertEqual(auth.calls, 0)
        XCTAssertEqual(settingsStore.loadResult, .loaded(on))
        XCTAssertEqual(store.items[a]?.payload?.appSettings, on)
        XCTAssertEqual(store.items[b]?.payload?.appSettings, on)
        XCTAssertEqual(store.items[a]?.payload?.value, "hunter2")
        XCTAssertEqual(store.items[b]?.label, "macspanso: :b")
    }

    func testSuccessfulDowngradeRecordsGrace() async {
        seed(settings: on)
        let ok = await access.authorizeDowngrade(reason: "x")
        XCTAssertTrue(ok)
        XCTAssertTrue(grace.isOpen(minutes: 2))
    }

    // MARK: - Turning Secret off

    func testAuthorizeAndRevealPromptsEvenWithGraceOpen() async {
        let id = seed(settings: on)
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertTrue(grace.isOpen(minutes: 2))
        let v = await access.authorizeAndReveal(id, reason: "Turn off secret")
        XCTAssertEqual(v, "hunter2")
        XCTAssertEqual(auth.calls, 2)
        XCTAssertEqual(auth.reasons.last, "Turn off secret")
    }

    func testAuthorizeAndRevealPromptsForUnprotectedSecretAndRecordsGrace() async {
        let id = seed(override: .notProtected, settings: off)
        let v = await access.authorizeAndReveal(id, reason: "Turn off secret")
        XCTAssertEqual(v, "hunter2")
        XCTAssertEqual(auth.calls, 1)
        XCTAssertTrue(grace.isOpen(minutes: 2))
    }

    func testAuthorizeAndRevealRefusedReturnsNil() async {
        let id = seed(settings: on)
        auth.result = false
        let v = await access.authorizeAndReveal(id, reason: "Turn off secret")
        XCTAssertNil(v)
        XCTAssertEqual(auth.calls, 1)
        XCTAssertFalse(grace.isOpen(minutes: 2))
        XCTAssertTrue(access.exists(id))
    }

    func testAuthorizeAndRevealMissingReturnsNilWithoutPrompt() async {
        let v = await access.authorizeAndReveal(UUID(), reason: "Turn off secret")
        XCTAssertNil(v)
        XCTAssertEqual(auth.calls, 0)
    }

    // MARK: - Override changes

    func testOverrideDowngradePromptsEvenWithGraceOpen() async throws {
        let id = seed(override: .protected, settings: off)
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.calls, 1)
        try await access.setOverride(.notProtected, for: id)
        XCTAssertEqual(auth.calls, 2)
        XCTAssertEqual(store.items[id]?.payload?.protection, .notProtected)
        XCTAssertEqual(access.override(for: id), .notProtected)
    }

    func testRefusedOverrideDowngradeChangesNothing() async {
        let id = seed(override: .protected, settings: off)
        auth.result = false
        do {
            try await access.setOverride(.useAppSetting, for: id)
            XCTFail("expected CancellationError")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(store.items[id]?.payload?.protection, .protected)
    }

    func testOverrideUpgradeDoesNotPrompt() async throws {
        let id = seed(override: .notProtected, settings: on)
        try await access.setOverride(.useAppSetting, for: id)
        XCTAssertEqual(auth.calls, 0)
        XCTAssertEqual(store.items[id]?.payload?.protection, .useAppSetting)
        XCTAssertEqual(store.items[id]?.payload?.value, "hunter2")
    }

    // MARK: - Store / delete / exists

    func testStoreSealsEffectiveSettingsAndCreatesMissingSettingsItem() throws {
        let id = UUID()
        try access.store(value: "s3cret", for: id, label: "macspanso: :new", override: .useAppSetting)
        XCTAssertEqual(store.items[id]?.payload,
                       SecretPayload(value: "s3cret", protection: .useAppSetting, appSettings: ProtectionSettings()))
        XCTAssertEqual(store.items[id]?.label, "macspanso: :new")
        XCTAssertEqual(settingsStore.saved, [ProtectionSettings()])
        XCTAssertTrue(access.exists(id))
    }

    func testStoreUsesStrictestCopyAndLeavesExistingSettingsItem() throws {
        seed(settings: on)
        settingsStore.loadResult = .loaded(off)
        let id = UUID()
        try access.store(value: "v", for: id, label: "macspanso: :n", override: .useAppSetting)
        XCTAssertEqual(store.items[id]?.payload?.appSettings, on)
        XCTAssertTrue(settingsStore.saved.isEmpty)
    }

    func testStoreRefusesToWeakenExistingOverride() {
        let id = seed(override: .protected, settings: off)
        XCTAssertThrowsError(try access.store(value: "new", for: id, label: "macspanso: :pw", override: .notProtected))
        XCTAssertEqual(store.items[id]?.payload?.value, "hunter2")
    }

    func testDeleteSecret() throws {
        let id = seed(settings: off)
        try access.deleteSecret(id)
        XCTAssertFalse(access.exists(id))
        XCTAssertNil(access.override(for: id))
    }

    // MARK: - Relabel (F-3)

    func testRelabelChangesOnlyTheLabelWithoutPrompting() throws {
        let id = seed(trigger: ":old", override: .protected, settings: on)
        let orphaned = Date(timeIntervalSince1970: 1_800_000_000)
        store.items[id]?.orphanedSince = orphaned
        let before = store.items[id]?.payload
        try access.relabel(id, label: "macspanso: :new")
        XCTAssertEqual(store.items[id]?.label, "macspanso: :new")
        XCTAssertEqual(store.items[id]?.payload, before)
        XCTAssertEqual(store.items[id]?.orphanedSince, orphaned)
        XCTAssertEqual(auth.calls, 0)
        XCTAssertEqual(store.setLabelCalls, 1)
    }

    func testRelabelWithUnchangedLabelWritesNothing() throws {
        let id = seed(trigger: ":pw", settings: off)
        try access.relabel(id, label: "macspanso: :pw")
        XCTAssertEqual(store.setLabelCalls, 0)
    }

    func testRelabelMissingItemThrows() {
        XCTAssertThrowsError(try access.relabel(UUID(), label: "macspanso: :x")) { error in
            XCTAssertEqual(error as? SecretAccessError, .missing)
        }
    }

    func testRelabelledTriggerNamesThePrompt() async throws {
        let id = seed(trigger: ":old", settings: on)
        try access.relabel(id, label: "macspanso: :new")
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.reasons, ["Expand secret :new"])
    }

    // MARK: - Reading errors (M-2)

    func testStoredOverrideDistinguishesMissingFromReadError() throws {
        let id = seed(override: .protected, settings: off)
        XCTAssertEqual(try access.storedOverride(for: id), .protected)
        XCTAssertNil(try access.storedOverride(for: UUID()))
        store.payloadReadError = KeychainError(status: -25308)
        XCTAssertThrowsError(try access.storedOverride(for: id))
    }

    // MARK: - Retype reason (M-5)

    func testRetypeModeAsksToTypeTheTriggerAgainInThePrompt() async {
        SecretAccess.retypeAfterPrompt = true
        let id = seed(trigger: ":vpnpw", settings: on)
        _ = await access.value(for: id, purpose: .expand)
        XCTAssertEqual(auth.reasons, ["Authenticate, then type :vpnpw again"])
    }

    func testRetypeModeKeepsTheRevealReason() async {
        SecretAccess.retypeAfterPrompt = true
        let id = seed(settings: on)
        _ = await access.value(for: id, purpose: .reveal)
        XCTAssertEqual(auth.reasons, ["Reveal secret"])
    }
}
