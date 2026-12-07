import Foundation
import Security

protocol CredentialStore {
    func key(for provider: ProviderID) throws -> String?
    func set(_ key: String, for provider: ProviderID) throws
    func remove(_ provider: ProviderID) throws
}

struct KeychainCredentials: CredentialStore {
    private let service = "io.github.gggqwosiw11cpu.nexusai.providers"

    func key(for provider: ProviderID) throws -> String? {
        guard let data = try data(account: provider.rawValue) else { return nil }
        guard let key = String(data: data, encoding: .utf8) else { throw CredentialError.unavailable }
        return key
    }

    func set(_ key: String, for provider: ProviderID) throws {
        try set(Data(key.utf8), account: provider.rawValue)
    }

    func remove(_ provider: ProviderID) throws {
        try remove(account: provider.rawValue)
    }

    func data(account: String) throws -> Data? {
        var attributes = query(account)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { throw CredentialError.unavailable }
        return data
    }

    func set(_ data: Data, account: String) throws {
        let attributes = query(account)
        let value = [kSecValueData as String: data]
        let updated = SecItemUpdate(attributes as CFDictionary, value as CFDictionary)
        if updated == errSecItemNotFound {
            var item = attributes.merging(value) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            if added == errSecDuplicateItem {
                try check(SecItemUpdate(attributes as CFDictionary, value as CFDictionary))
            } else {
                try check(added)
            }
        } else {
            try check(updated)
        }
    }

    func remove(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw CredentialError.unavailable }
    }
}

enum CredentialError: LocalizedError {
    case unavailable, missing, invalid

    var errorDescription: String? {
        switch self {
        case .unavailable: return "The iOS Keychain is unavailable."
        case .missing: return "Add an API key in Provider Settings."
        case .invalid: return "Enter a valid API key."
        }
    }
}
