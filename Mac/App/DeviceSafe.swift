import CryptoKit
import Foundation
import LocalAuthentication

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
