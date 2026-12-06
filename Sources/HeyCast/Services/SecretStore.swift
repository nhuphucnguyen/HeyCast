import Foundation
import Security

/// Assistant API keys in the login Keychain, one generic-password item per
/// provider account (see AgentConfig.keyAccount). Values are cached so
/// repeated requests don't hit the Keychain (or its access prompts) again.
/// Keys the Keychain refused live in config.json instead (Config.
/// fallbackAPIKeys) and are mirrored here so lookups find them too.
enum SecretStore {
    private static let service = "com.heycast.app.agent-api-key"
    private static var cache: [String: String] = [:]
    private static var fileKeys: [String: String] = [:]
    private static let lock = NSLock()

    static func setFileKeys(_ keys: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        fileKeys = keys
    }

    static func get(_ account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let key = fileKeys[account] { return key }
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
            add[kSecAttrLabel as String] = "HeyCast API key (\(account))"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            NSLog("HeyCast: Keychain write for '%@' failed (%d)", account, status)
            return false
        }
        cache[account] = value
        return true
    }

    static func delete(_ account: String) {
        lock.lock(); defer { lock.unlock() }
        let status = SecItemDelete(baseQuery(account) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            NSLog("HeyCast: Keychain delete for '%@' failed (%d)", account, status)
        }
        cache[account] = nil
    }

    /// Accounts with a stored key. Reads attributes only, so listing never
    /// triggers a Keychain access prompt.
    static func accounts() -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    private static func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
