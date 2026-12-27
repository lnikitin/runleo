import Foundation
import AsterleoCore
import Security

/// What the app and its widgets have in common.
enum Shared {
    static let group = "group.io.github.lnikitin.asterleo"

    static let directory: URL = {
        #if os(macOS)
        // The program for the Mac has no parts that run on their own, so its data stays in its own folder.
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Asterleo", isDirectory: true)
        #else
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Asterleo", isDirectory: true)
        #endif
    }()

    static let storage = Storage(directory: directory)
    static let tokens = Keychain()
    /// How the app finds a server that has moved, and the page with new versions
    static let service: Service = {
        let service = Service(data: Bundle.main.url(forResource: "service", withExtension: "json").flatMap { try? Data(contentsOf: $0) } ?? Data())
        assert(!service.stores.isEmpty, "design/service.json is not in the app")
        return service
    }()
    /// Address of the public service, set when the app is built. Empty in builds for self-hosting.
    static let server = Bundle.main.object(forInfoDictionaryKey: "AsterleoServer") as? String ?? ""
    /// Only the app makes the key of a new account: it has to show the recovery code.
    static let syncer = Syncer(storage: storage, tokens: tokens, makesKeys: Bundle.main.bundleURL.pathExtension != "appex", server: server, service: service)
}

/// The device token never leaves this device: it is not in backups and not in iCloud Keychain. The key of the account may
/// go to the other Apple devices of the user through iCloud Keychain, which Apple cannot read either.
struct Keychain: TokenStore {
    /// Where the secrets may be, the best place first. The group is the same on the iPhone and the Mac.
    private static let places: [[CFString: Any]] = {
        var places: [[CFString: Any]] = []
        if let group = Bundle.main.object(forInfoDictionaryKey: "AsterleoKeychain") as? String, !group.isEmpty {
            places.append([kSecAttrAccessGroup: group, kSecUseDataProtectionKeychain: true])
        }
        #if os(iOS)
        places.append([kSecAttrAccessGroup: Shared.group, kSecUseDataProtectionKeychain: true])
        #else
        places.append([:])  // The login keychain, for a program that is not signed with a certificate of Apple
        #endif
        return places
    }()

    private func query(_ account: String, _ place: [CFString: Any], everywhere: Bool? = nil) -> [CFString: Any] {
        var q = place
        q[kSecClass] = kSecClassGenericPassword
        q[kSecAttrService] = "Asterleo"
        q[kSecAttrAccount] = account
        guard !place.isEmpty else { return q }
        q[kSecAttrSynchronizable] = everywhere ?? kSecAttrSynchronizableAny
        if let everywhere { q[kSecAttrAccessible] = everywhere ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }
        return q
    }

    private func read(_ account: String) -> Data? {
        for place in Self.places {
            var q = query(account, place), result: CFTypeRef?
            q[kSecReturnData] = true
            if SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess { return result as? Data }
        }
        return nil
    }

    private func write(_ account: String, _ data: Data?, everywhere: Bool) {
        for place in Self.places { SecItemDelete(query(account, place) as CFDictionary) }
        guard let data else { return }
        // Without iCloud Keychain the key stays on this device.
        for place in Self.places {
            for everywhere in everywhere && !place.isEmpty ? [true, false] : [false] {
                var q = query(account, place, everywhere: everywhere)
                q[kSecValueData] = data
                if SecItemAdd(q as CFDictionary, nil) == errSecSuccess { return }
            }
        }
        assertionFailure("keychain")
    }

    func token() -> String? { read("token").map { String(decoding: $0, as: UTF8.self) } }
    func setToken(_ token: String?) { write("token", token.map { Data($0.utf8) }, everywhere: false) }
    func secret(of account: String) -> Data? { read("key \(account)") }
    func setSecret(_ secret: Data?, of account: String) { write("key \(account)", secret, everywhere: true) }
}
