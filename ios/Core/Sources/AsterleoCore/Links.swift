import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// Links to shared lists, and the envelopes in which their members get a new secret.

private extension Data {
    var url: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }

    init?(url: String) {
        let text = url.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: text + String(repeating: "=", count: (4 - text.count % 4) % 4))
    }
}

/// The list and the secret from which its keys come
public struct ListLink: Hashable, Sendable {
    public let list: String
    let secret: Data

    init(list: String, secret: Data) { (self.list, self.secret) = (list, secret) }

    private static func mark(_ data: Data) -> Data { Data(SHA256.hash(data: Data("asterleo share".utf8) + data).prefix(2)) }

    /// - Parameter web: the address of the web version. Without one the link opens the app.
    func text(web: String) -> String {
        let data = (Data(secret: list.replacingOccurrences(of: "-", with: "")) ?? Data()) + secret
        return (web.isEmpty ? "asterleo://share/" : "\(web)#share=") + (data + Self.mark(data)).url
    }

    /// From a link, from the address that opens the app, or from a text with one of them in it
    public init?(in text: String) {
        for m in text.matches(of: #/(?:#share=|asterleo://share/)([A-Za-z0-9_-]+)/#) {
            guard m.1.count == 46, let data = Data(url: String(m.1)), data.count == 34, Self.mark(data.prefix(32)) == data.suffix(2) else { continue }
            let h = data.prefix(16).hex
            var parts: [Substring] = [], rest = Substring(h)
            for n in [8, 4, 4, 4, 12] {
                parts.append(rest.prefix(n))
                rest = rest.dropFirst(n)
            }
            self.init(list: parts.joined(separator: "-"), secret: Data(data[16..<32]))
            return
        }
        return nil
    }
}

/// The keys of a member on P-256: a number, and the two coordinates of the point that belongs to it
struct Pocket: Sendable {
    let secret: String, open: String

    init(secret: String, open: String) { (self.secret, self.open) = (secret, open) }

    init() {
        let key = P256.KeyAgreement.PrivateKey()
        self.init(secret: key.rawRepresentation.url, open: key.publicKey.rawRepresentation.url)
    }

    /// The same for both sides, and nobody else can compute it.
    private static func between(_ mine: String, _ theirs: String, _ list: String, _ check: String) -> SymmetricKey? {
        guard let mine = Data(url: mine).flatMap({ try? P256.KeyAgreement.PrivateKey(rawRepresentation: $0) }),
              let theirs = Data(url: theirs).flatMap({ try? P256.KeyAgreement.PublicKey(rawRepresentation: $0) }),
              let common = try? mine.sharedSecretFromKeyAgreement(with: theirs) else { return nil }
        return SymmetricKey(data: Keys.derive(common.withUnsafeBytes { Data($0) }, "share/\(list)/\(check)"))
    }

    /// The new secret of a list for one member. Nil if [theirs] is not a key.
    static func seal(_ mine: String, _ theirs: String, _ list: String, _ keys: Keys) -> String? {
        guard let key = between(mine, theirs, list, keys.check), let box = try? AES.GCM.seal(keys.secret, using: key, authenticating: Data("asterleo/1/\(list)".utf8)) else { return nil }
        return (Data([1]) + Data(box.nonce) + box.ciphertext + box.tag).base64EncodedString()
    }

    /// Nil if it is not from the one whose public key [theirs] is, or not the secret that the server talks about.
    static func open(_ mine: String, _ theirs: String, _ list: String, _ check: String, _ envelope: String) -> Data? {
        guard let raw = Data(base64Encoded: envelope), raw.count >= 29, raw[0] == 1, let key = between(mine, theirs, list, check),
              let box = try? AES.GCM.SealedBox(combined: raw.dropFirst()),
              let secret = try? AES.GCM.open(box, using: key, authenticating: Data("asterleo/1/\(list)".utf8)), secret.count == 16, Keys(secret: secret).check == check
        else { return nil }
        return secret
    }
}
