import Foundation
import Security

/// Agent API keys in the login Keychain, one generic-password item per
/// account (the agent's alias). Values are cached so repeated config saves
/// and reloads don't hit the Keychain (or its access prompts) again.
enum SecretStore {
    private static let service = "com.heycast.app.agent-api-key"
    private static var cache: [String: String] = [:]
    private static let lock = NSLock()

    static func get(_ account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[account] { return cached }
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            if status != errSecItemNotFound { NSLog("HeyCast: Keychain read for '%@' failed (%d)", account, status) }
            return nil
        }
        cache[account] = value
        return value
    }

    @discardableResult
    static func set(_ value: String, for account: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if cache[account] == value { return true }
        let data = Data(value.utf8)
        var status = SecItemUpdate(baseQuery(account) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(account)
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "HeyCast agent API key (\(account))"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            NSLog("HeyCast: Keychain write for '%@' failed (%d)", account, status)
            return false
        }
        cache[account] = value
        return true
    }

    /// Deletes stored keys whose account is not in `keep` (renamed or
    /// removed agents).
    static func removeAll(except keep: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return }
        for account in items.compactMap({ $0[kSecAttrAccount as String] as? String }) where !keep.contains(account) {
            SecItemDelete(baseQuery(account) as CFDictionary)
            cache[account] = nil
        }
    }

    private static func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
