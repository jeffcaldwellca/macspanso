// macspanso/Views/SecretSection.swift
import SwiftUI
import AppKit

/// The editor's Secret toggle, masked value field with reveal, and protection override.
/// Decisions live in `SecretEditState`; this view only drives them and talks to `SecretAccess`.
struct SecretSection: View {
    @Binding var state: SecretEditState
    @Binding var draft: EspansoMatch
    /// nil when secrets aren't available (unit tests, or setup failed): no toggle is offered.
    let access: SecretAccess?
    let isFormMatch: Bool

    @State private var isBusy = false
    @State private var isRevealed = false
    /// The stored value after an authenticated reveal. View state only, never written anywhere.
    @State private var revealedValue: String?
    @State private var notice: String?

    var body: some View {
        if let access {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Secret", isOn: Binding(
                    get: { state.isSecret },
                    set: { $0 ? turnOn() : turnOff(access) }
                ))
                .disabled(isFormMatch || isBusy || (state.isSecret && !state.canTurnOff))
                .help(isFormMatch ? "Form matches can't be secret"
                                  : "Keep the replacement in your login Keychain; the match file only references it")

                if state.isSecret {
                    if state.isUnreadable {
                        Label("Couldn't read this secret from the Keychain", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if state.isMissingOnThisMac && state.newValue == nil {
                        Label("Secret not set on this Mac — enter it to use this match here",
                              systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    valueField(access)
                    if let caption = state.variablesNotice(for: draft) {
                        Label(caption, systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Picker("Protection", selection: $state.override) {
                        ForEach(ProtectionOverride.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .fixedSize()
                    // An unreadable item's current override is unknown; a secret not on this Mac
                    // has no item to hold an override until a value is entered.
                    .disabled(isBusy || state.isUnreadable || (state.isMissingOnThisMac && state.newValue == nil))
                }

                if let error = state.validationError(isFormMatch: isFormMatch) {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                if let notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .onDisappear { hideRevealed() }
        } else if state.isSecret {
            Label("Secrets are unavailable right now — this match's value can't be viewed or changed.",
                  systemImage: "lock.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func valueField(_ access: SecretAccess) -> some View {
        let placeholder = state.hasStoredValue ? "Stored in Keychain — type to replace" : "Secret value"
        return HStack(spacing: 6) {
            Group {
                if isRevealed {
                    TextField(placeholder, text: Binding(
                        get: { state.newValue ?? revealedValue ?? "" },
                        // With the stored value on screen, an emptied field must stay empty (not
                        // snap back to the stored value) while the user retypes.
                        set: { text in
                            if text.isEmpty && revealedValue != nil { state.newValue = "" } else { state.setTypedValue(text) }
                        }
                    ))
                    .autocorrectionDisabled()
                } else {
                    SecureField(placeholder, text: Binding(
                        get: { state.newValue ?? "" },
                        // An emptied field means "keep the stored value".
                        set: { state.setTypedValue($0) }
                    ))
                }
            }
            .textFieldStyle(.roundedBorder)
            .font(.system(.body, design: .monospaced))

            Button {
                toggleReveal(access)
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
            }
            .buttonStyle(.borderless)
            .disabled(isBusy)
            .help(isRevealed ? "Hide" : "Reveal")
        }
    }

    // MARK: - Actions

    private func turnOn() {
        hideRevealed()
        notice = nil
        state.turnOn(seed: draft.replace)
    }

    private func turnOff(_ access: SecretAccess) {
        // A Keychain read error must never look like "nothing stored" and delete a real item.
        guard state.canTurnOff else { return }
        hideRevealed()
        guard state.turningOffNeedsAuthorization, let id = state.existingID else {
            // Nothing stored to protect: the typed value (if any) becomes the replacement.
            let typed = state.turnOff()
            if draft.isSecret {
                draft = SecretReference.makePlain(draft, value: typed ?? "")
                if typed == nil { draft.replace = nil }
            } else if let typed {
                draft.replace = typed
            }
            notice = nil
            return
        }
        isBusy = true
        Task { @MainActor in
            defer { isBusy = false }
            // Refused or missing: the toggle stays on.
            guard let stored = await access.authorizeAndReveal(id, reason: "Turn off secret") else {
                notice = "Secret is still on — authentication was cancelled"
                return
            }
            let typed = state.turnOff()
            draft = SecretReference.makePlain(draft, value: typed ?? stored)
            notice = "Saving writes this text into the match file as plain text and removes it from the Keychain."
        }
    }

    private func toggleReveal(_ access: SecretAccess) {
        if isRevealed { hideRevealed(); return }
        // A value typed here (or nothing stored yet) needs no authentication to show.
        guard state.newValue == nil, state.hasStoredValue, let id = state.existingID else {
            isRevealed = true
            return
        }
        isBusy = true
        Task { @MainActor in
            defer { isBusy = false }
            switch await access.value(for: id, purpose: .reveal) {
            case .value(let v):
                revealedValue = v
                isRevealed = true
                notice = nil
            case .failure(.denied):
                notice = "Not revealed — authentication was cancelled"
            case .failure:
                notice = "Couldn't read the secret from the Keychain"
            }
        }
    }

    private func hideRevealed() {
        isRevealed = false
        revealedValue = nil
    }
}

/// Shown once after an existing plain match becomes a secret: copies made before the change may
/// still hold its text.
enum OlderCopiesNotice {
    @MainActor
    static func present() {
        let alert = NSAlert()
        alert.messageText = "Older copies may still contain this text"
        alert.informativeText = "macspanso's snapshots of your match files may still hold the old plain text, "
            + "and copies outside macspanso (git history, Dropbox or iCloud versions) can't be cleaned from here."
        alert.addButton(withTitle: "Delete All Snapshots")
        alert.addButton(withTitle: "Keep Snapshots")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try BackupManager.deleteAllSnapshots()
        } catch {
            let failure = NSAlert()
            failure.messageText = "Couldn't delete all snapshots"
            failure.informativeText = error.localizedDescription
            failure.runModal()
        }
    }
}
