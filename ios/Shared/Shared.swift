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
    /// Only the app makes the key of a new account: it has to show the recovery code.
    static let syncer = Syncer(storage: storage, tokens: tokens, makesKeys: Bundle.main.bundleURL.pathExtension != "appex")
}

/// The device token never leaves this iPhone: it is not in backups and not in iCloud Keychain. The key of the account may
/// go to the other Apple devices of the user through iCloud Keychain, which Apple cannot read either.
struct Keychain: TokenStore {
    private func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "RunLeo", kSecAttrAccount: account,
         kSecAttrAccessGroup: Shared.group, kSecUseDataProtectionKeychain: true, kSecAttrSynchronizable: kSecAttrSynchronizableAny]
    }

    private func read(_ account: String) -> Data? {
        var q = query(account), result: CFTypeRef?
        q[kSecReturnData] = true
        return SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    @discardableResult
    private func write(_ account: String, _ data: Data?, everywhere: Bool) -> OSStatus {
        SecItemDelete(query(account) as CFDictionary)
        guard let data else { return errSecSuccess }
        var q = query(account)
        q[kSecValueData] = data
        q[kSecAttrSynchronizable] = everywhere
        q[kSecAttrAccessible] = everywhere ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil)
    }

    func token() -> String? { read("token").map { String(decoding: $0, as: UTF8.self) } }

    func setToken(_ token: String?) {
        let status = write("token", token.map { Data($0.utf8) }, everywhere: false)
        assert(status == errSecSuccess, "keychain: \(status)")
    }

    func secret(of account: String) -> Data? { read("key \(account)") }

    func setSecret(_ secret: Data?, of account: String) {
        // Without iCloud Keychain the key stays on this iPhone.
        if write("key \(account)", secret, everywhere: true) != errSecSuccess { write("key \(account)", secret, everywhere: false) }
    }
}
