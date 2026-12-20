import Foundation
import Security

final class HostVault {
    static let shared = HostVault()

    private let service = "com.nailong.ark.remote.vault"
    private let account = "ark.remote.hosts.v1"
    private let fallbackKey = "ark.remote.hosts.v1.fallback"
    private let lock = NSLock()

    private init() {}

    func read() -> String? {
        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess,
           let data = item as? Data,
           let str = String(data: data, encoding: .utf8) {
            return str
        }

        return UserDefaults.standard.string(forKey: fallbackKey)
    }

    func write(_ json: String) throws {
        lock.lock()
        defer { lock.unlock() }

        guard let data = json.data(using: .utf8) else {
            throw NSError(domain: "HostVault", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid UTF-8"])
        }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        var keychainSucceeded = (updateStatus == errSecSuccess)

        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            keychainSucceeded = (addStatus == errSecSuccess)
        }

        if keychainSucceeded {
            UserDefaults.standard.removeObject(forKey: fallbackKey)
        } else {
            UserDefaults.standard.set(json, forKey: fallbackKey)
        }
    }
}
