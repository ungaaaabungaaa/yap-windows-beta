import Foundation
import Security

/// API keys live in the login keychain, scoped per server host.
enum OsmoKeyStore {
    private static let service = "com.yap-dictate.app.osmodive"

    private static func query(_ server: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: server,
        ]
    }

    static func read(_ server: String?) -> String? {
        guard let server, !server.isEmpty else { return nil }
        var q = query(server)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String, for server: String) throws {
        let data = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(query(server) as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound {
            let addQuery = query(server).merging(data) { existing, _ in existing }
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw OsmoDiveError("The key could not be saved in the keychain.")
        }
    }

    static func delete(_ server: String) {
        SecItemDelete(query(server) as CFDictionary)
    }
}
