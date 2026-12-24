import Foundation
import RunLeoCore
import Security

/// What the app and its widgets have in common.
enum Shared {
    static let group = "group.io.github.lnikitin.runleo"

    static let directory: URL = {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("RunLeo", isDirectory: true)
    }()

    static let storage = Storage(directory: directory)
    static let tokens = Keychain()
    static let syncer = Syncer(storage: storage, tokens: tokens)
}

/// The device token. It never leaves this iPhone: it is not in backups and not in iCloud Keychain.
struct Keychain: TokenStore {
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "RunLeo", kSecAttrAccount: "token",
         kSecAttrAccessGroup: Shared.group, kSecUseDataProtectionKeychain: true]
    }

    func token() -> String? {
        var q = query, result: CFTypeRef?
        q[kSecReturnData] = true
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setToken(_ token: String?) {
        SecItemDelete(query as CFDictionary)
        guard let token else { return }
        var q = query
        q[kSecValueData] = Data(token.utf8)
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        assert(status == errSecSuccess, "keychain: \(status)")
    }
}
