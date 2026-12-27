import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// The key of an account and what is made with it. The first device makes the secret, 16 random bytes, and it never leaves
/// the devices of the user: a new one gets it from a QR code or from the recovery code. See server/tools/asterleo.py.
public struct Keys: Equatable, Sendable {
    public let secret: Data
    private let names: Data, rows: Data
    /// What the server knows: it tells a right code from a wrong one.
    let check: String
    /// For a shared list: whoever says it to the server has the link.
    let word: String

    public init(secret: Data) {
        self.secret = secret
        names = Self.derive(secret, "ids")
        rows = Self.derive(secret, "rows")
        check = Self.derive(secret, "check").prefix(16).hex
        word = Self.derive(secret, "word").prefix(16).hex
    }

    static func new() -> Keys { Keys(secret: random()) }
    /// 16 random bytes
    static func random() -> Data { SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) } }

    /// HKDF with SHA-256.
    static func derive(_ secret: Data, _ purpose: String) -> Data { hmac(hmac(Data("asterleo".utf8), secret), Data(purpose.utf8) + [1]) }

    private static func hmac(_ key: Data, _ message: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key))) }

    /// The name of a row on the server. Nobody can tell the id or the table from it.
    func name(_ table: DataTable, _ id: String) -> String { Self.hmac(names, Data("\(table.rawValue)/\(id)".utf8)).prefix(16).hex }

    /// The id and the key of a file from another app. They are the same at every import and on every device, so that nothing comes twice.
    func file(_ source: String) -> (id: String, key: Data) {
        (Self.hmac(names, Data("file/\(source)".utf8)).prefix(16).hex, Self.hmac(names, Data("file key/\(source)".utf8)))
    }

    func seal(_ table: DataTable, _ row: Row, nonce: Data? = nil) throws -> String {
        var text = try JSONValue.object(row.wire.merging(["t": .string(table.rawValue)]) { $1 }).data()
        let step = text.count <= 1024 ? 128 : 1024
        text.append(Data(repeating: 32, count: (step - text.count % step) % step))  // the length of a title is nobody's business
        let n = try nonce.map { try AES.GCM.Nonce(data: $0) } ?? AES.GCM.Nonce()
        let box = try AES.GCM.seal(text, using: SymmetricKey(data: rows), nonce: n, authenticating: Data("asterleo/1/\(name(table, row["id"]?.string ?? ""))".utf8))
        return (Data([1]) + Data(n) + box.ciphertext + box.tag).base64EncodedString()
    }

    /// Returns nil if this is not something that a device with the same key has made.
    func open(_ name: String, _ data: String) -> (DataTable, Row)? {
        guard let raw = Data(base64Encoded: data), raw.count >= 29, raw[0] == 1,
              let box = try? AES.GCM.SealedBox(combined: raw.dropFirst()),
              let text = try? AES.GCM.open(box, using: SymmetricKey(data: rows), authenticating: Data("asterleo/1/\(name)".utf8)),
              var row = (try? JSONValue.parse(text))?.object,
              let table = row.removeValue(forKey: "t")?.string.flatMap(DataTable.init(rawValue:)),
              let id = row["id"]?.string, self.name(table, id) == name
        else { return nil }
        return (table, row)
    }

    /// Sealed by an app that is newer than this one: it cannot be read here, but it is not damaged either.
    static func isNewer(_ data: String) -> Bool { Data(base64Encoded: data)?.first.map { $0 != 1 } ?? false }

    // MARK: Recovery code

    private static let letters = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")  // no I, L, O and U: they are easily misread
    private static let qr = "ASTERLEO:"

    private static func checksum(_ secret: Data) -> UInt32 {
        let hash = Array(SHA256.hash(data: Data("asterleo code".utf8) + secret).prefix(2))
        return UInt32(hash[0]) << 4 | UInt32(hash[1]) >> 4
    }

    /// 128 bits of the secret and 12 of the checksum, five bits in a character.
    public var recoveryCode: String {
        var code: [Character] = [], bits: UInt32 = 0, count = 0
        func add(_ value: UInt32, _ size: Int) {
            bits = bits << size | value
            count += size
            while count >= 5 {
                count -= 5
                code.append(Self.letters[Int(bits >> count & 31)])
            }
        }
        for b in secret { add(UInt32(b), 8) }
        add(Self.checksum(secret), 12)
        return stride(from: 0, to: code.count, by: 4).map { String(code[$0..<$0 + 4]) }.joined(separator: "-")
    }

    /// What the QR code says.
    public var qrText: String { Self.qr + recoveryCode.replacingOccurrences(of: "-", with: "") }

    /// The key from what the user has typed or scanned, or nil if there is a mistake in it.
    public init?(code: String) {
        var text = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if text.hasPrefix(Self.qr) { text.removeFirst(Self.qr.count) }
        let same: [Character: Character] = ["O": "0", "I": "1", "L": "1"]
        let digits = text.filter { !$0.isWhitespace && !"-\u{2010}\u{2011}\u{2013}\u{2014}".contains($0) }.map { Self.letters.firstIndex(of: same[$0] ?? $0) }
        guard digits.count == 28, !digits.contains(nil) else { return nil }
        var secret = Data(), bits: UInt32 = 0, count = 0
        for d in digits {
            bits = bits << 5 | UInt32(d!)
            count += 5
            if count >= 8, secret.count < 16 {
                count -= 8
                secret.append(UInt8(truncatingIfNeeded: bits >> count))
            }
        }
        guard Self.checksum(secret) == bits & 0xfff else { return nil }
        self.init(secret: secret)
    }
}

extension Sequence where Element == UInt8 {
    var hex: String { map { String($0 >> 4, radix: 16) + String($0 & 15, radix: 16) }.joined() }
}

func sha256(_ text: String) -> [UInt8] { Array(SHA256.hash(data: Data(text.utf8))) }
