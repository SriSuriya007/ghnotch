import Foundation
import Security

/// Stores small secrets (the AI API key). Abstracted so the live app uses the
/// Keychain while tests use an in-memory implementation (the CI runner has no
/// usable login keychain).
protocol SecretStoring {
    func string(for key: String) -> String?
    func set(_ value: String?, for key: String)
}

extension SecretStoring {
    /// Convenience for the single secret this app stores today.
    var apiKey: String {
        get { string(for: SecretKey.apiKey) ?? "" }
        nonmutating set { set(newValue.isEmpty ? nil : newValue, for: SecretKey.apiKey) }
    }
}

enum SecretKey {
    static let apiKey = "ai.apiKey"
}

/// Keychain-backed secret store (generic password items, scoped to the app's
/// service identifier).
struct KeychainSecretStore: SecretStoring {
    private let service = "company.gh.notch"

    func string(for key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func set(_ value: String?, for key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        guard let value, let data = value.data(using: .utf8) else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            for (attrKey, attrValue) in attributes {
                insert[attrKey] = attrValue
            }
            SecItemAdd(insert as CFDictionary, nil)
        }
    }
}

/// In-memory secret store for tests and previews.
final class InMemorySecretStore: SecretStoring {
    private var storage: [String: String] = [:]

    func string(for key: String) -> String? { storage[key] }

    func set(_ value: String?, for key: String) {
        if let value { storage[key] = value } else { storage.removeValue(forKey: key) }
    }
}
