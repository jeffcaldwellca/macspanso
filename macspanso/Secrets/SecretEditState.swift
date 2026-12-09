// macspanso/Secrets/SecretEditState.swift
import Foundation

/// The match editor's secret decisions, kept out of SwiftUI so they can be tested.
///
/// The draft match keeps its plain shape while Secret is being turned on (the YAML reference is
/// applied at save time); an existing secret's draft keeps the reference shape until Secret is
/// turned off. `newValue` is the only place a typed value lives, and only while the editor is open.
struct SecretEditState: Equatable {
    var isSecret: Bool
    /// The Keychain id the YAML already references (nil for a plain or brand-new match).
    var existingID: UUID?
    /// A value typed in the editor; nil means "keep what's stored".
    var newValue: String?
    var override: ProtectionOverride
    var originalOverride: ProtectionOverride
    /// The YAML references a secret this Mac's Keychain doesn't have.
    var isMissingOnThisMac: Bool
    /// Reading the Keychain item threw (e.g. a locked keychain): nothing is known about it, so
    /// the override shown is a guess and Secret can't be turned off (that would delete a real
    /// item without authenticating).
    var isUnreadable = false

    enum SavePlan: Equatable {
        case plain
        /// `value` is nil when the user didn't type a new value: the stored one is kept.
        /// `overrideChanged` means `setOverride` must run (it may prompt) before anything is written.
        case writeSecret(id: UUID, value: String?, overrideChanged: Bool)
        /// Write the plain YAML, then delete the Keychain item.
        case convertToPlain(id: UUID)
    }

    /// Stands in for the not-yet-created id when validating a new secret.
    static let validationPlaceholderID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    @MainActor
    static func initial(for match: EspansoMatch, access: SecretAccess?) -> SecretEditState {
        guard let id = match.secretID else {
            return SecretEditState(isSecret: false, existingID: nil, newValue: nil, override: .useAppSetting,
                                   originalOverride: .useAppSetting, isMissingOnThisMac: false)
        }
        var override = ProtectionOverride.useAppSetting
        var missing = false
        var unreadable = false
        if let access {
            do {
                if let stored = try access.storedOverride(for: id) {
                    override = stored
                } else {
                    missing = true
                }
            } catch {
                unreadable = true
            }
        }
        return SecretEditState(isSecret: true, existingID: id, newValue: nil, override: override,
                               originalOverride: override, isMissingOnThisMac: missing, isUnreadable: unreadable)
    }

    /// Whether the Secret toggle may be turned off.
    var canTurnOff: Bool { !isUnreadable }

    /// After a secret → plain save: delete the Keychain item only if no remaining match (in any
    /// file) still references it. Otherwise orphan reconciliation handles it later.
    static func shouldDeleteAfterConvertingToPlain(_ id: UUID, remaining: [EspansoMatch]) -> Bool {
        !remaining.contains { $0.secretID == id }
    }

    var isDirty: Bool {
        isSecret != (existingID != nil) || newValue != nil || override != originalOverride
    }

    /// Whether the Keychain holds this secret's value (so it can be revealed, and turning
    /// Secret off reveals it).
    var hasStoredValue: Bool { existingID != nil && !isMissingOnThisMac }

    /// Turning off a stored secret puts its value back into the YAML: authenticate first.
    var turningOffNeedsAuthorization: Bool { isSecret && hasStoredValue }

    /// What either value field (masked or revealed) typed. An empty field means "keep what's
    /// stored". For a secret not on this Mac there is then nothing to attach an override to, so a
    /// picker change is dropped rather than shown but never saved.
    mutating func setTypedValue(_ text: String) {
        newValue = text.isEmpty ? nil : text
        if newValue == nil && isMissingOnThisMac { override = originalOverride }
    }

    /// Secret on: the current replacement text becomes the value to store.
    mutating func turnOn(seed draftReplace: String?) {
        isSecret = true
        if let seed = draftReplace, !seed.isEmpty, seed != SecretReference.placeholder {
            newValue = seed
        }
    }

    /// Secret off. Returns the typed value, if any, for the plain replacement. For a stored
    /// secret the caller must have authenticated (`turningOffNeedsAuthorization`).
    mutating func turnOff() -> String? {
        let typed = newValue
        isSecret = false
        newValue = nil
        override = originalOverride
        return typed
    }

    func validationError(isFormMatch: Bool) -> String? {
        guard isSecret else { return nil }
        if isFormMatch { return "Form matches can't be secret" }
        if let v = newValue {
            if v.isEmpty { return "Secret can't be empty" }
        } else if existingID == nil {
            // A new secret needs a value. An existing reference whose value isn't on this Mac
            // can still be saved (e.g. a trigger rename): the reference is kept as is.
            return "Secret can't be empty"
        }
        return nil
    }

    /// What `MatchValidator` should check: the YAML shape that will actually be written, so the
    /// replacement/var checks don't fire on a secret.
    func validationTarget(for draft: EspansoMatch) -> EspansoMatch {
        isSecret ? SecretReference.makeSecret(draft, id: existingID ?? Self.validationPlaceholderID) : draft
    }

    /// `draftReplace` is the draft's plain replacement; a brand-new secret with no typed value
    /// falls back to it.
    func savePlan(draftReplace: String?) -> SavePlan {
        guard isSecret else {
            return existingID.map { .convertToPlain(id: $0) } ?? .plain
        }
        guard let id = existingID else {
            return .writeSecret(id: UUID(), value: newValue ?? draftReplace, overrideChanged: false)
        }
        return .writeSecret(id: id, value: newValue,
                            overrideChanged: hasStoredValue && override != originalOverride)
    }

    /// The Keychain half of a `.writeSecret` save, run before the YAML is written. The override
    /// goes first (it may prompt, and `store` refuses to weaken it); then the value, only when one
    /// was typed (which also writes `label`). Without a new value, an existing item is relabelled
    /// when the trigger changed. Returns nil on success, else the message to show; never includes
    /// the value.
    @MainActor
    func writeKeychain(id: UUID, value: String?, overrideChanged: Bool, label: String,
                       access: SecretAccess?) async -> String? {
        guard value != nil || overrideChanged else {
            relabelIfStored(id: id, label: label, access: access)
            return nil
        }
        guard let access else { return "Not saved — secrets are unavailable right now" }
        do {
            if overrideChanged { try await access.setOverride(override, for: id) }
            if let value {
                try access.store(value: value, for: id, label: label, override: override)
            } else {
                relabelIfStored(id: id, label: label, access: access)
            }
            return nil
        } catch is CancellationError {
            return "Not saved — authentication was cancelled"
        } catch let error as KeychainError {
            return "Not saved — the Keychain returned error \(error.status)"
        } catch {
            return "Not saved — the secret couldn't be written to the Keychain"
        }
    }

    /// The label is cosmetic (prompt and notification text), so a failure never blocks the save.
    @MainActor
    private func relabelIfStored(id: UUID, label: String, access: SecretAccess?) {
        guard existingID == id, hasStoredValue else { return }
        try? access?.relabel(id, label: label)
    }

    /// Shown while a plain match is being converted whose text uses `{{…}}` or that has
    /// variables: a secret is typed verbatim and the reference replaces the vars.
    func variablesNotice(for draft: EspansoMatch) -> String? {
        guard isSecret, existingID == nil else { return nil }
        let text = newValue ?? draft.replace ?? ""
        guard text.contains("{{") || !(draft.vars ?? []).isEmpty else { return nil }
        return "Variables aren't expanded in a secret — this text is stored as-is "
            + "and the match's variables will be removed."
    }

    /// Ruling: the older-copies notice is for an existing plain match turned into a secret.
    func showsOlderCopiesNotice(isNewMatch: Bool) -> Bool {
        !isNewMatch && isSecret && existingID == nil
    }

    static func keychainLabel(for match: EspansoMatch) -> String {
        SecretAccess.labelPrefix + match.primaryTrigger
    }
}

// Never print a value, even by accident (`print`, string interpolation, test failure messages).
extension SecretEditState: CustomStringConvertible {
    var description: String {
        "SecretEditState(isSecret: \(isSecret), existingID: \(existingID?.uuidString ?? "nil"), "
            + "newValue: \(newValue == nil ? "nil" : "<redacted>"), override: \(override), "
            + "originalOverride: \(originalOverride), isMissingOnThisMac: \(isMissingOnThisMac), "
            + "isUnreadable: \(isUnreadable))"
    }
}

// `dump` and debuggers walk the mirror, not `description`: redact there too.
// Keep this and `description` in sync with the stored properties.
extension SecretEditState: CustomReflectable {
    var customMirror: Mirror {
        Mirror(self, children: [
            "isSecret": isSecret, "existingID": existingID as Any,
            "newValue": newValue == nil ? "nil" : "<redacted>",
            "override": override, "originalOverride": originalOverride,
            "isMissingOnThisMac": isMissingOnThisMac, "isUnreadable": isUnreadable,
        ], displayStyle: .struct)
    }
}

extension SecretEditState.SavePlan: CustomReflectable {
    var customMirror: Mirror {
        Mirror(self, children: ["plan": description], displayStyle: .enum)
    }
}

extension SecretEditState.SavePlan: CustomStringConvertible {
    var description: String {
        switch self {
        case .plain: return "plain"
        case .writeSecret(let id, let value, let overrideChanged):
            return "writeSecret(id: \(id.uuidString), value: \(value == nil ? "nil" : "<redacted>"), "
                + "overrideChanged: \(overrideChanged))"
        case .convertToPlain(let id): return "convertToPlain(id: \(id.uuidString))"
        }
    }
}
