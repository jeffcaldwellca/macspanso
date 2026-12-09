// macspansoTests/InMemorySecretStore.swift
import Foundation
import Security
@testable import macspanso

final class InMemorySecretStore: SecretStore {
    /// Tests may mutate this directly to simulate tampering (overwrite/delete behind a consumer's back).
    /// A nil payload models an item whose data is undecodable.
    var items: [UUID: (payload: SecretPayload?, label: String, orphanedSince: Date?)] = [:]
    /// When set, `payload(for:)` throws it (models a Keychain read error, e.g. a locked keychain).
    var payloadReadError: Error?
    private(set) var setLabelCalls = 0

    func payload(for id: UUID) throws -> SecretPayload? {
        if let payloadReadError { throw payloadReadError }
        return items[id]?.payload
    }

    func info(for id: UUID) throws -> SecretItemInfo? {
        items[id].map { SecretItemInfo(id: id, label: $0.label, orphanedSince: $0.orphanedSince) }
    }

    func allItems() throws -> [SecretItemInfo] {
        items.map { SecretItemInfo(id: $0.key, label: $0.value.label, orphanedSince: $0.value.orphanedSince) }
    }

    func save(id: UUID, payload: SecretPayload, label: String) throws {
        items[id] = (payload, label, items[id]?.orphanedSince)
    }

    func setOrphanedSince(_ date: Date?, for id: UUID) throws {
        guard items[id] != nil else { throw KeychainError(status: errSecItemNotFound) }
        items[id]?.orphanedSince = date
    }

    func setLabel(_ label: String, for id: UUID) throws {
        guard items[id] != nil else { throw KeychainError(status: errSecItemNotFound) }
        setLabelCalls += 1
        items[id]?.label = label
    }

    func delete(id: UUID) throws { items[id] = nil }
}

final class InMemoryProtectionSettingsStore: ProtectionSettingsStore {
    var loadResult: SettingsLoad
    var saved: [ProtectionSettings] = []
    var saveError: Error?

    init(loadResult: SettingsLoad = .missing) { self.loadResult = loadResult }

    func load() -> SettingsLoad { loadResult }

    func save(_ s: ProtectionSettings) throws {
        if let saveError { throw saveError }
        saved.append(s)
        loadResult = .loaded(s)
    }
}
