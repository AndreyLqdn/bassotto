import CryptoKit
import Foundation
import Security

/// The shared secret that links exactly two Macs.
///
/// One Mac calls ``create()``, which generates a random 256-bit key and returns a
/// pairing code to read aloud or paste. The other Mac calls ``join(code:)``. Both
/// then derive the same unguessable ntfy topic and the same message key from it.
/// The key lives in the login Keychain (generic password, service `Bassotto.pairing`);
/// the device id and display name live in UserDefaults. No account, no server state.
struct Pairing: Sendable {
    /// The 256-bit master key both Macs share.
    let key: SymmetricKey
    /// This Mac's random, stable device id (not secret, only used to skip our own messages).
    let deviceID: String

    /// Creates a pairing from a key you already have. Does not touch the Keychain.
    init(key: SymmetricKey, deviceID: String = Pairing.localDeviceID) {
        self.key = key
        self.deviceID = deviceID
    }

    /// The ntfy topic both Macs publish to and subscribe to: `bassotto-` + 32 hex chars
    /// derived with HKDF, so it reveals nothing about the key and cannot be guessed.
    var topic: String {
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("topic".utf8), outputByteCount: 16)
        return "bassotto-" + derived.withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
    }

    /// The key used to encrypt envelopes and photos (derived, so the master key is never used directly).
    var messageKey: SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("message".utf8), outputByteCount: 32)
    }

    /// The pairing code for this key, so it can be shown again later.
    var code: String { Pairing.encode(key: key) }

    // MARK: Encryption

    /// Encrypts with ChaChaPoly and returns the combined representation (nonce + ciphertext + tag).
    func seal(_ plaintext: Data) throws -> Data {
        try ChaChaPoly.seal(plaintext, using: messageKey).combined
    }

    /// Decrypts data produced by ``seal(_:)`` on either Mac. Throws if it was not ours or was tampered with.
    func open(_ combined: Data) throws -> Data {
        try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: combined), using: messageKey)
    }

    // MARK: Lifecycle

    /// The pairing stored in the Keychain, or nil if this Mac is not paired.
    static var current: Pairing? {
        guard let data = PairingKeychain.read(), data.count == 32 else { return nil }
        return Pairing(key: SymmetricKey(data: data))
    }

    /// Generates a new key, stores it and returns it with the code to give the other Mac.
    static func create() -> (Pairing, code: String) {
        let key = SymmetricKey(size: .bits256)
        PairingKeychain.write(key.withUnsafeBytes { Data($0) })
        let pairing = Pairing(key: key)
        return (pairing, pairing.code)
    }

    /// Decodes a code typed or pasted from the other Mac, stores the key and returns the pairing.
    static func join(code: String) throws -> Pairing {
        let key = try decode(code: code)
        PairingKeychain.write(key.withUnsafeBytes { Data($0) })
        return Pairing(key: key)
    }

    /// Forgets the key. Messages already on disk stay; nothing new can be read or sent.
    static func unpair() {
        PairingKeychain.delete()
    }

    // MARK: Device identity

    private static let deviceIDKey = "Bassotto.messages.deviceID"
    private static let displayNameKey = "Bassotto.messages.displayName"

    /// A random id for this Mac, created on first use and kept in UserDefaults.
    static var localDeviceID: String {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: deviceIDKey) { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: deviceIDKey)
        return id
    }

    /// The name the other Mac sees. Defaults to the first word of the macOS user's full name.
    static var displayName: String {
        get {
            if let name = UserDefaults.standard.string(forKey: displayNameKey), !name.isEmpty { return name }
            return NSFullUserName().split(separator: " ").first.map(String.init) ?? "Me"
        }
        set { UserDefaults.standard.set(newValue, forKey: displayNameKey) }
    }

    // MARK: Code format

    /// Why a pairing code was rejected.
    enum CodeError: LocalizedError {
        case invalidCharacter(Character)
        case wrongLength
        case checksumMismatch

        var errorDescription: String? {
            switch self {
            case .invalidCharacter(let c): "“\(c)” isn’t part of a pairing code."
            case .wrongLength: "That code is too short or too long. Check that you copied all of it."
            case .checksumMismatch: "That code has a typo somewhere. Check it letter by letter."
            }
        }
    }

    /// Crockford base32: digits and capitals without I, L, O, U, so it reads aloud cleanly.
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let groupSize = 5
    private static let checksumBytes = 2

    /// Encodes the key plus a 2-byte SHA-256 checksum as Crockford base32 in dash-separated
    /// groups of five, e.g. `7K3QF-…` (11 groups, 55 characters).
    static func encode(key: SymmetricKey) -> String {
        let raw = key.withUnsafeBytes { Data($0) }
        let payload = raw + Data(SHA256.hash(data: raw).prefix(checksumBytes))
        var chars: [Character] = []
        var buffer = 0
        var bits = 0
        for byte in payload {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                chars.append(alphabet[(buffer >> bits) & 31])
            }
            buffer &= (1 << bits) - 1
        }
        if bits > 0 { chars.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return stride(from: 0, to: chars.count, by: groupSize)
            .map { String(chars[$0..<min($0 + groupSize, chars.count)]) }
            .joined(separator: "-")
    }

    /// Decodes a pairing code. Ignores case, spaces and dashes, and accepts the
    /// usual look-alikes (O for 0, I and L for 1). Verifies the checksum.
    static func decode(code: String) throws -> SymmetricKey {
        var values: [Int] = []
        for ch in code.uppercased() {
            if ch == "-" || ch == " " || ch.isNewline || ch == "\t" { continue }
            let normalized: Character = switch ch {
            case "O": "0"
            case "I", "L": "1"
            default: ch
            }
            guard let index = alphabet.firstIndex(of: normalized) else { throw CodeError.invalidCharacter(ch) }
            values.append(index)
        }
        let byteCount = 32 + checksumBytes
        guard values.count == (byteCount * 8 + 4) / 5 else { throw CodeError.wrongLength }
        var bytes = Data()
        var buffer = 0
        var bits = 0
        for value in values {
            buffer = (buffer << 5) | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((buffer >> bits) & 0xFF))
            }
            buffer &= (1 << bits) - 1
        }
        guard bytes.count >= byteCount else { throw CodeError.wrongLength }
        let raw = bytes.prefix(32)
        let checksum = bytes.dropFirst(32).prefix(checksumBytes)
        guard Data(SHA256.hash(data: raw).prefix(checksumBytes)) == Data(checksum) else { throw CodeError.checksumMismatch }
        return SymmetricKey(data: raw)
    }
}

/// Minimal generic-password Keychain storage for the pairing key.
private enum PairingKeychain {
    static let service = "Bassotto.pairing"
    static let account = "shared-key"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func read() -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func write(_ data: Data) {
        delete()
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        q[kSecAttrLabel as String] = "Bassotto pairing key"
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
