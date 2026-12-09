// macspanso/Secrets/KeychainSecretStore.swift
import Foundation
import Security

final class KeychainSecretStore: SecretStore {
    static let defaultService = "com.macspanso.secret"
    private let service: String

    init(service: String = KeychainSecretStore.defaultService) {
        self.service = service
    }

    private func query(for id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString]
    }

    private static func makeFormatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }

    private static func info(from attrs: [String: Any]) -> SecretItemInfo? {
        guard let account = attrs[kSecAttrAccount as String] as? String,
              let id = UUID(uuidString: account) else { return nil }
        let label = attrs[kSecAttrLabel as String] as? String ?? ""
        var orphaned: Date?
        if let data = attrs[kSecAttrGeneric as String] as? Data,
           let text = String(data: data, encoding: .utf8), !text.isEmpty {
            orphaned = makeFormatter().date(from: text)
        }
        return SecretItemInfo(id: id, label: label, orphanedSince: orphaned)
    }

    func payload(for id: UUID) throws -> SecretPayload? {
        var q = query(for: id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SecretPayload.self, from: data)
    }

    func info(for id: UUID) throws -> SecretItemInfo? {
        var q = query(for: id)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let attrs = result as? [String: Any] else { return nil }
        return Self.info(from: attrs)
    }

    func allItems() throws -> [SecretItemInfo] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecReturnAttributes as String: true,
                                kSecMatchLimit as String: kSecMatchLimitAll]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        let list = result as? [[String: Any]] ?? []
        return list.compactMap(Self.info(from:))
    }

    func save(id: UUID, payload: SecretPayload, label: String) throws {
        let data = try JSONEncoder().encode(payload)
        let update: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrLabel as String: label]
        let status = SecItemUpdate(query(for: id) as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError(status: status) }
        var add = query(for: id)
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = label
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
    }

    func setOrphanedSince(_ date: Date?, for id: UUID) throws {
        let generic = date.map { Data(Self.makeFormatter().string(from: $0).utf8) } ?? Data()
        let update: [String: Any] = [kSecAttrGeneric as String: generic]
        let status = SecItemUpdate(query(for: id) as CFDictionary, update as CFDictionary)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func setLabel(_ label: String, for id: UUID) throws {
        let update: [String: Any] = [kSecAttrLabel as String: label]
        let status = SecItemUpdate(query(for: id) as CFDictionary, update as CFDictionary)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func delete(id: UUID) throws {
        let status = SecItemDelete(query(for: id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}
