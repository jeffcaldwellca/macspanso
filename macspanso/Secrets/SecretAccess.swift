import Foundation
import AppKit
import Combine

/// Remembers the app that was frontmost before an authentication prompt so it can be
/// re-activated before the secret is typed into it.
@MainActor
protocol FocusRestoring: AnyObject {
    /// Captures the frontmost app now; the returned closure re-activates it.
    func captureFrontmost() -> () -> Void
}

final class WorkspaceFocusRestorer: FocusRestoring {
    nonisolated init() {}

    func captureFrontmost() -> () -> Void {
        let app = NSWorkspace.shared.frontmostApplication
        return {
            guard let app, !app.isTerminated else { return }
            if #available(macOS 14.0, *) {
                app.activate()
            } else {
                app.activate(options: .activateIgnoringOtherApps)
            }
        }
    }
}

enum SecretAccessError: Error, Equatable {
    /// The secret's Keychain item is absent or its payload doesn't decode.
    case missing
    /// `store` would weaken an existing secret's override; call `setOverride` (which
    /// authenticates) first.
    case downgradeNeedsAuthorization
}

/// The single gate between secret values and anything that wants them (the socket server,
/// the editor's reveal). Decides whether authentication is needed, keeps the shared grace
/// window, and owns every write that affects protection.
///
/// Protection is recomputed from the Keychain on every call: the effective app settings are the
/// strictest of the settings item and every payload's sealed copy, so tampering with the
/// settings item alone can't weaken anything. Never logs, and never puts a value in an error or
/// notification.
@MainActor
final class SecretAccess: ObservableObject {
    enum Purpose: Equatable {
        /// espanso expansion via the helper (focus is restored / retype applies).
        case expand
        /// Showing the value in macspanso's own UI.
        case reveal
    }

    /// When true, an expansion that needed a prompt types nothing and asks the user to retype
    /// the trigger (it then expands within the grace window). Used if focus can't be restored
    /// reliably after the prompt.
    static var retypeAfterPrompt = false

    nonisolated static let labelPrefix = "macspanso: "

    /// Fallback trigger name for notifications when the Keychain item (and its label) is
    /// absent, e.g. resolved from the YAML. Never consulted for protection decisions.
    var triggerLookup: (@MainActor (UUID) -> String?)?

    private let secrets: SecretStore
    private let settingsStore: ProtectionSettingsStore
    private let authenticator: Authenticator
    private let grace: GraceWindow
    private let notifier: SecretNotifying
    private let focus: FocusRestoring
    private struct InFlightAuthentication {
        let id: UUID
        let purpose: Purpose
        let token: UUID
        let task: Task<Bool, Never>
    }
    /// The expansion/reveal prompt currently on screen. Only requests for the same secret and
    /// purpose share its result; any other request waits for it and then re-evaluates.
    private var inFlightAuthentication: InFlightAuthentication?

    init(store: SecretStore, settings: ProtectionSettingsStore, authenticator: Authenticator,
         grace: GraceWindow, notifier: SecretNotifying, focus: FocusRestoring = WorkspaceFocusRestorer()) {
        self.secrets = store
        self.settingsStore = settings
        self.authenticator = authenticator
        self.grace = grace
        self.notifier = notifier
        self.focus = focus
    }

    // MARK: - Reading

    func value(for id: UUID, purpose: Purpose) async -> SecretWireResponse {
        while true {
            let trigger = triggerName(for: id)
            let payload: SecretPayload
            do {
                guard let p = try secrets.payload(for: id) else {
                    notifier.notify("Secret for \(trigger) isn't set on this Mac")
                    return .failure(.missing)
                }
                payload = p
            } catch {
                return .failure(.error)
            }

            let state = effectiveState(including: payload)
            let isProtected = ProtectionPolicy.isProtected(override: payload.protection, effective: state.settings,
                                                           settingsUnreadable: state.settingsUnreadable)
            guard isProtected, !grace.isOpen(minutes: state.settings.graceMinutes) else {
                return .value(payload.value)
            }
            // Retype mode: the expansion right after a prompt for this secret goes through
            // even when the grace period is 0.
            if purpose == .expand && grace.consumeRetypePass(for: id) {
                return .value(payload.value)
            }

            let restoreFocus: (() -> Void)?
            let authenticated: Bool
            if let inFlight = inFlightAuthentication {
                guard inFlight.id == id && inFlight.purpose == purpose else {
                    // A prompt for a different secret or purpose proves nothing for this request.
                    // Wait for it to finish (one prompt on screen at a time), then start over: the
                    // grace window may now cover us, or we prompt for ourselves.
                    _ = await inFlight.task.value
                    continue
                }
                // Same secret, same purpose: share the prompt already on screen.
                restoreFocus = nil
                authenticated = await inFlight.task.value
            } else {
                restoreFocus = purpose == .expand ? focus.captureFrontmost() : nil
                authenticated = await startAuthentication(id: id, purpose: purpose,
                                                          reason: Self.promptReason(for: purpose, trigger: trigger))
            }
            guard authenticated else { return .failure(.denied) }

            if purpose == .expand && Self.retypeAfterPrompt {
                grace.grantRetypePass(for: id)
                notifier.notify("Authenticated — type \(trigger) again")
                return .failure(.retype)
            }
            restoreFocus?()
            return .value(payload.value)
        }
    }

    /// In retype mode the expansion types nothing, so the prompt says what to do next.
    private static func promptReason(for purpose: Purpose, trigger: String) -> String {
        switch purpose {
        case .expand:
            return retypeAfterPrompt ? "Authenticate, then type \(trigger) again" : "Expand secret \(trigger)"
        case .reveal:
            return "Reveal secret"
        }
    }

    /// Puts a prompt on screen as the in-flight authentication. The task records grace and
    /// clears itself before completing, so every waiter resumes with both already done.
    private func startAuthentication(id: UUID, purpose: Purpose, reason: String) async -> Bool {
        let token = UUID()
        let authenticator = self.authenticator
        let task = Task { () -> Bool in
            let ok = await authenticator.authenticate(reason: reason)
            if ok { self.grace.record() }
            if self.inFlightAuthentication?.token == token { self.inFlightAuthentication = nil }
            return ok
        }
        inFlightAuthentication = InFlightAuthentication(id: id, purpose: purpose, token: token, task: task)
        return await task.value
    }

    /// The effective (strictest) app-wide settings.
    var settings: ProtectionSettings { effectiveState(including: nil).settings }

    func exists(_ id: UUID) -> Bool {
        ((try? secrets.payload(for: id)) ?? nil) != nil
    }

    func override(for id: UUID) -> ProtectionOverride? {
        ((try? secrets.payload(for: id)) ?? nil)?.protection
    }

    /// Like `override(for:)`, but a Keychain read error throws instead of looking like "not set
    /// on this Mac". nil means the item is absent (or its data doesn't decode).
    func storedOverride(for id: UUID) throws -> ProtectionOverride? {
        try secrets.payload(for: id)?.protection
    }

    /// Keeps the item's label (`macspanso: <trigger>`) in step with a renamed trigger. The label
    /// isn't secret, so this never prompts; it writes nothing when the label is already current.
    func relabel(_ id: UUID, label: String) throws {
        guard let info = try secrets.info(for: id) else { throw SecretAccessError.missing }
        guard info.label != label else { return }
        objectWillChange.send()
        try secrets.setLabel(label, for: id)
    }

    // MARK: - Protection changes

    /// Always prompts, whatever the grace window says; records grace on success.
    func authorizeDowngrade(reason: String) async -> Bool {
        let ok = await authenticator.authenticate(reason: reason)
        if ok { grace.record() }
        return ok
    }

    /// Turning Secret off: one prompt that both authorizes the downgrade and hands back the value
    /// to write into the YAML. Always prompts, whatever the grace window says (like
    /// `authorizeDowngrade`); records grace on success. nil when refused or the item is missing.
    func authorizeAndReveal(_ id: UUID, reason: String) async -> String? {
        guard exists(id) else { return nil }
        guard await authorizeDowngrade(reason: reason) else { return nil }
        // Re-read: the item may have changed while the prompt was up.
        return ((try? secrets.payload(for: id)) ?? nil)?.value
    }

    /// Downgrades (turning require-auth off, lengthening grace) need authentication; refusal
    /// throws `CancellationError` and changes nothing. On success saves the settings item and
    /// rewrites every payload's sealed copy.
    func updateSettings(_ new: ProtectionSettings) async throws {
        if ProtectionPolicy.isDowngrade(from: settings, to: new) {
            guard await authorizeDowngrade(reason: "Change secret protection settings") else {
                throw CancellationError()
            }
        }
        objectWillChange.send()
        // Settings item first: for an upgrade it takes effect at once; for a downgrade the
        // payload copies keep enforcing the old value until all of them are rewritten.
        try settingsStore.save(new)
        for item in try secrets.allItems() {
            guard var payload = try secrets.payload(for: item.id) else { continue }
            payload.appSettings = new
            try secrets.save(id: item.id, payload: payload, label: item.label)
        }
    }

    /// Same downgrade rule as `updateSettings`; rewrites that secret's payload.
    func setOverride(_ newOverride: ProtectionOverride, for id: UUID) async throws {
        guard let current = try secrets.payload(for: id) else { throw SecretAccessError.missing }
        let appRequiresAuth = effectiveState(including: current).settings.requireAuth
        if ProtectionPolicy.isDowngrade(from: current.protection, to: newOverride, appRequiresAuth: appRequiresAuth) {
            guard await authorizeDowngrade(reason: "Lower protection for secret \(triggerName(for: id))") else {
                throw CancellationError()
            }
        }
        // Re-read: the item may have changed while the prompt was up.
        guard var payload = try secrets.payload(for: id), let info = try secrets.info(for: id) else {
            throw SecretAccessError.missing
        }
        objectWillChange.send()
        payload.protection = newOverride
        try secrets.save(id: id, payload: payload, label: info.label)
    }

    /// Creates or updates a secret without prompting. The payload seals the current effective
    /// settings; a missing settings item is created from them. Refuses to weaken an existing
    /// secret's override (that goes through `setOverride`).
    func store(value: String, for id: UUID, label: String, override: ProtectionOverride) throws {
        let state = effectiveState(including: nil)
        if let existing = try secrets.payload(for: id),
           ProtectionPolicy.isDowngrade(from: existing.protection, to: override,
                                        appRequiresAuth: state.settings.requireAuth) {
            throw SecretAccessError.downgradeNeedsAuthorization
        }
        objectWillChange.send()
        if state.settingsItem == .missing && !state.settingsUnreadable {
            try settingsStore.save(state.settings)
        }
        try secrets.save(id: id, payload: SecretPayload(value: value, protection: override, appSettings: state.settings),
                       label: label)
    }

    /// Removes the Keychain item (secret → plain conversion; the caller authorizes the downgrade).
    func deleteSecret(_ id: UUID) throws {
        objectWillChange.send()
        try secrets.delete(id: id)
    }

    // MARK: - Helpers

    private struct EffectiveState {
        var settings: ProtectionSettings
        var settingsItem: SettingsLoad
        var settingsUnreadable: Bool
    }

    /// Folds the settings item with every payload's sealed copy. If the Keychain can't be
    /// enumerated or a payload read fails, the result is treated like an unreadable settings
    /// item (everything protected, no grace): fail closed.
    private func effectiveState(including extra: SecretPayload?) -> EffectiveState {
        let item = settingsStore.load()
        var copies: [ProtectionSettings] = extra.map { [$0.appSettings] } ?? []
        var readFailed = false
        do {
            for info in try secrets.allItems() {
                if let p = try secrets.payload(for: info.id) { copies.append(p.appSettings) }
            }
        } catch {
            readFailed = true
        }
        let unreadable = item == .unreadable || readFailed
        let effective = ProtectionPolicy.effectiveSettings(item: unreadable ? .unreadable : item, payloadCopies: copies)
        return EffectiveState(settings: effective, settingsItem: item, settingsUnreadable: unreadable)
    }

    /// The trigger shown in prompts and notifications: from the Keychain label, else the
    /// lookup fallback. Never from the request.
    private func triggerName(for id: UUID) -> String {
        if let label = (try? secrets.info(for: id))??.label {
            return label.hasPrefix(Self.labelPrefix) ? String(label.dropFirst(Self.labelPrefix.count)) : label
        }
        return triggerLookup?(id) ?? "this match"
    }
}
