// macspanso/Secrets/SecretStore.swift
import Foundation

enum ProtectionOverride: String, Codable, CaseIterable {
    case useAppSetting, protected, notProtected

    var title: String {
        switch self {
        case .useAppSetting: return "Use app setting"
        case .protected: return "Protected"
        case .notProtected: return "Not protected"
        }
    }
}

/// The sealed Keychain item data: the secret and everything controlling its protection.
struct SecretPayload: Codable, Equatable {
    var value: String
    var protection: ProtectionOverride
    var appSettings: ProtectionSettings
}

// Never render the value, even by accident (interpolation, `dump`, test failure messages).
extension SecretPayload: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        "SecretPayload(value: <redacted>, protection: \(protection), appSettings: \(appSettings))"
    }

    var debugDescription: String { description }

    var customMirror: Mirror {
        Mirror(self, children: ["value": "<redacted>", "protection": protection, "appSettings": appSettings],
               displayStyle: .struct)
    }
}

/// Item attributes only (never the secret data).
struct SecretItemInfo: Equatable {
    let id: UUID
    var label: String
    var orphanedSince: Date?
}

/// Keychain failure. Carries only the OSStatus, never any secret material.
struct KeychainError: Error, Equatable {
    let status: OSStatus
}

protocol SecretStore: AnyObject {
    /// nil when the item is absent or its data does not decode.
    func payload(for id: UUID) throws -> SecretPayload?
    func info(for id: UUID) throws -> SecretItemInfo?
    func allItems() throws -> [SecretItemInfo]
    /// Upsert. A newly created item has `orphanedSince == nil`; an update leaves it unchanged.
    func save(id: UUID, payload: SecretPayload, label: String) throws
    func setOrphanedSince(_ date: Date?, for id: UUID) throws
    /// Updates only the item's label (not secret: never prompts, never touches the data).
    func setLabel(_ label: String, for id: UUID) throws
    func delete(id: UUID) throws
}
