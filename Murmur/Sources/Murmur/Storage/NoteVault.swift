import CryptoKit
import Foundation
import LocalAuthentication

/// How locked notes are kept. Every note is sealed with AES-256-GCM under one random key. The key lies in the Keychain of
/// this device behind Face ID or the passcode, and a second time next to the notes, sealed with the recovery code. The code
/// itself is stored nowhere: without the device and without the code nobody can read the notes.
enum NoteVault {
    struct Header: Codable, Equatable {
        var id = UUID()
        /// The key under the recovery code.
        var wrapped: Data
        /// The user has said they wrote the code down.
        var codeSaved = false
        /// Two devices may each have made one before they met: the first of them is used from then on.
        var created: Date?
        /// Vaults whose notes have moved into this one, under a key of its own. Nothing is sealed for them any more.
        var replaces: [UUID]?

        static func order(_ a: Header, _ b: Header) -> Bool {
            (a.created ?? .distantPast, a.id.uuidString) < (b.created ?? .distantPast, b.id.uuidString)
        }

        /// A code made later replaces the earlier one, whole.
        static func merged(_ base: Header?, _ mine: Header, _ theirs: Header, mineIsLater later: Bool) -> Header {
            guard mine.wrapped == theirs.wrapped else { return Merge.value(base, mine, theirs, mineIsLater: later) }
            var h = mine
            h.codeSaved = mine.codeSaved || theirs.codeSaved
            return h
        }
    }

    enum Failure: LocalizedError, Equatable {
        case noPasscode, cancelled, needsCode, wrongCode, keychain(Int32), notSaved, noPicture, noEnclave
        var errorDescription: String? {
            switch self {
            case .noPasscode: loc("Сначала включите код-пароль на этом устройстве: без него закрытые заметки не защитить")
            case .cancelled: nil
            case .needsCode: loc("На этом устройстве нет ключа. Введите код восстановления")
            case .wrongCode: loc("Код не подходит")
            case .keychain(let n): loc("Связка ключей ответила ошибкой \(Int(n))")
            case .notSaved: loc("Не удалось сохранить заметки")
            case .noPicture: loc("Не все картинки этой заметки есть на устройстве. Дождитесь синхронизации")
            case .noEnclave: loc("На этом Mac нет Secure Enclave: ключ негде хранить")
            }
        }
    }

    // MARK: Notes

    /// Ties the sealed text to its note, so that one cannot be passed off as another.
    private static func label(_ note: UUID, _ vault: UUID) -> Data { Data("murmeow.note.1|\(vault.uuidString)|\(note.uuidString)".utf8) }

    static func seal(_ t: NoteText, note: UUID, vault: UUID, key: SymmetricKey) throws -> Data {
        try AES.GCM.seal(JSONEncoder().encode(t), using: key, authenticating: label(note, vault)).combined!
    }

    static func open(_ d: Data, note: UUID, vault: UUID, key: SymmetricKey) throws -> NoteText {
        try JSONDecoder().decode(NoteText.self, from: AES.GCM.open(.init(combined: d), using: key, authenticating: label(note, vault)))
    }

    // MARK: Pictures

    private static func label(picture: UUID) -> Data { Data("murmeow.picture.1|\(picture.uuidString)".utf8) }

    static func seal(picture d: Data, _ id: UUID, key: Data) throws -> Data {
        try AES.GCM.seal(d, using: SymmetricKey(data: key), authenticating: label(picture: id)).combined!
    }

    static func open(picture d: Data, _ id: UUID, key: Data) throws -> Data {
        try AES.GCM.open(.init(combined: d), using: SymmetricKey(data: key), authenticating: label(picture: id))
    }

    // MARK: The recovery code

    /// Without I, L, O and U, which are easily taken for something else.
    private static let letters = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    /// 32 letters, 160 random bits: too many to try, so no slow hashing is needed.
    static func newCode() -> String {
        var g = SystemRandomNumberGenerator()
        let all = (0..<32).map { _ in letters.randomElement(using: &g)! }
        return stride(from: 0, to: 32, by: 4).map { String(all[$0..<$0 + 4]) }.joined(separator: "-")
    }

    /// As it may be typed: small letters, spaces, O for 0.
    static func tidy(_ code: String) -> String? {
        let s = code.uppercased().compactMap { c -> Character? in
            switch c { case "O": "0"; case "I", "L": "1"; case "-", " ", "\n", "\t", "–", "—": nil; default: c }
        }
        return s.count == 32 && s.allSatisfy(letters.contains) ? String(s) : nil
    }

    private static func wrapper(_ code: String, _ vault: UUID) throws -> SymmetricKey {
        guard let c = tidy(code) else { throw Failure.wrongCode }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: .init(data: Data(c.utf8)), salt: Data(vault.uuidString.utf8), info: Data("murmeow-notes-recovery-1".utf8), outputByteCount: 32)
    }

    static func wrap(_ key: SymmetricKey, code: String, vault: UUID) throws -> Data {
        try AES.GCM.seal(key.withUnsafeBytes { Data($0) }, using: wrapper(code, vault)).combined!
    }

    static func unwrap(_ h: Header, code: String) throws -> SymmetricKey {
        let w = try wrapper(code, h.id)
        do { return SymmetricKey(data: try AES.GCM.open(.init(combined: h.wrapped), using: w)) } catch { throw Failure.wrongCode }
    }
}

/// Where the key lies.
protocol KeySafe: Sendable {
    /// Asks the user who they are.
    func ask(_ reason: String) async throws -> LAContext
    func save(_ key: Data, for vault: UUID) throws
    /// nil when there is no key for it here.
    func read(_ vault: UUID, _ asked: LAContext) async throws -> Data?
}

extension KeySafe {
    func ask(_ reason: String) async throws -> LAContext {
        let c = LAContext()
        guard c.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { throw NoteVault.Failure.noPasscode }
        do { try await c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) } catch { throw NoteVault.Failure.cancelled }
        return c
    }
}

#if os(macOS)
/// The Keychain refuses such keys to an app without a developer's signature, so on a Mac the key is sealed by the Secure
/// Enclave, which asks for Touch ID or the password. The file is of no use on another Mac.
struct DeviceSafe: KeySafe {
    private struct Slip: Codable { var enclave: Data; var guest: Data; var sealed: Data }
    var root = FileStore.root

    private func file(_ vault: UUID) -> URL { root.appending(path: "Note keys/\(vault.uuidString)") }

    private static func wrapper(_ s: SharedSecret, _ vault: UUID) -> SymmetricKey {
        s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(vault.uuidString.utf8), sharedInfo: Data("murmeow-notes-mac-1".utf8), outputByteCount: 32)
    }

    func save(_ key: Data, for vault: UUID) throws { try save(key, for: vault, [.privateKeyUsage, .userPresence]) }

    func save(_ key: Data, for vault: UUID, _ flags: SecAccessControlCreateFlags) throws {
        guard SecureEnclave.isAvailable else { throw NoteVault.Failure.noEnclave }
        guard let guarded = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, nil) else { throw NoteVault.Failure.noPasscode }
        let own = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: guarded), guest = P256.KeyAgreement.PrivateKey()
        let sealed = try AES.GCM.seal(key, using: Self.wrapper(guest.sharedSecretFromKeyAgreement(with: own.publicKey), vault)).combined!
        let to = file(vault)
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Slip(enclave: own.dataRepresentation, guest: guest.publicKey.rawRepresentation, sealed: sealed)).write(to: to, options: .atomic)
    }

    @concurrent func read(_ vault: UUID, _ asked: LAContext) async throws -> Data? {
        guard let d = try? Data(contentsOf: file(vault)), let s = try? JSONDecoder().decode(Slip.self, from: d),
              // Made by another Mac, as after moving to a new one: the recovery code is needed.
              let own = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: s.enclave, authenticationContext: asked) else { return nil }
        do {
            let secret = try own.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(rawRepresentation: s.guest))
            return try AES.GCM.open(.init(combined: s.sealed), using: Self.wrapper(secret, vault))
        } catch let e as LAError where [.userCancel, .appCancel, .systemCancel, .authenticationFailed].contains(e.code) {
            throw NoteVault.Failure.cancelled
        }
    }
}
#else
/// The Keychain, behind Face ID or the passcode. The key never leaves the device, not even in a backup.
struct DeviceSafe: KeySafe {
    private func item(_ vault: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "murmeow.notes", kSecAttrAccount as String: vault.uuidString, kSecUseDataProtectionKeychain as String: true]
    }

    func save(_ key: Data, for vault: UUID) throws {
        var add = item(vault)
        SecItemDelete(add as CFDictionary)
        add[kSecValueData as String] = key
        guard let guarded = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil) else { throw NoteVault.Failure.noPasscode }
        add[kSecAttrAccessControl as String] = guarded
        let s = SecItemAdd(add as CFDictionary, nil)
        guard s == errSecSuccess else { throw NoteVault.Failure.keychain(s) }
    }

    @concurrent func read(_ vault: UUID, _ asked: LAContext) async throws -> Data? {
        var q = item(vault)
        q[kSecReturnData as String] = true
        q[kSecUseAuthenticationContext as String] = asked
        var out: AnyObject?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        switch s {
        case errSecSuccess: return out as? Data
        case errSecItemNotFound: return nil
        case errSecUserCanceled, errSecAuthFailed: throw NoteVault.Failure.cancelled
        default: throw NoteVault.Failure.keychain(s)
        }
    }
}
#endif
