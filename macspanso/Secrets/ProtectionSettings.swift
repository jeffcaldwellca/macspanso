// macspanso/Secrets/ProtectionSettings.swift
import Foundation
import Security

struct ProtectionSettings: Codable, Equatable {
    var requireAuth: Bool = false
    var graceMinutes: Int = 2
    static let graceChoices = [0, 1, 2, 5, 15]
}

enum SettingsLoad: Equatable {
    case missing
    case loaded(ProtectionSettings)
    case unreadable
}

protocol ProtectionSettingsStore: AnyObject {
    func load() -> SettingsLoad
    func save(_ s: ProtectionSettings) throws
}

final class KeychainProtectionSettingsStore: ProtectionSettingsStore {
    private let service: String
    private let account: String

    init(service: String = "com.macspanso.settings", account: String = "settings") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func load() -> SettingsLoad {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let data = result as? Data,
              let s = try? JSONDecoder().decode(ProtectionSettings.self, from: data) else { return .unreadable }
        return .loaded(s)
    }

    func save(_ s: ProtectionSettings) throws {
        let data = try JSONEncoder().encode(s)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError(status: status) }
        var add = query
        add[kSecValueData as String] = data
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
    }
}

enum ProtectionPolicy {
    /// The strictest of the settings item and every payload's copy.
    static func effectiveSettings(item: SettingsLoad, payloadCopies: [ProtectionSettings]) -> ProtectionSettings {
        var result: ProtectionSettings
        switch item {
        case .loaded(let s): result = s
        case .missing:
            // No item means no constraint from it: seed from the copies when there are any
            // (so the default grace doesn't mask a copy's longer value), else the defaults.
            result = payloadCopies.first ?? ProtectionSettings()
        case .unreadable: result = ProtectionSettings(requireAuth: true, graceMinutes: 0)
        }
        for copy in payloadCopies {
            result.requireAuth = result.requireAuth || copy.requireAuth
            result.graceMinutes = min(result.graceMinutes, copy.graceMinutes)
        }
        return result
    }

    static func isProtected(override: ProtectionOverride, effective: ProtectionSettings, settingsUnreadable: Bool) -> Bool {
        if settingsUnreadable { return true }
        switch override {
        case .protected: return true
        case .notProtected: return false
        case .useAppSetting: return effective.requireAuth
        }
    }

    static func isDowngrade(from: ProtectionSettings, to: ProtectionSettings) -> Bool {
        (from.requireAuth && !to.requireAuth) || to.graceMinutes > from.graceMinutes
    }

    static func isDowngrade(from: ProtectionOverride, to: ProtectionOverride, appRequiresAuth: Bool) -> Bool {
        func strength(_ o: ProtectionOverride) -> Int {
            switch o {
            case .protected: return 2
            case .notProtected: return 0
            case .useAppSetting: return appRequiresAuth ? 2 : 0
            }
        }
        return strength(to) < strength(from)
    }
}
