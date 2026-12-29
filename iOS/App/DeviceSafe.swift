import CryptoKit
import Foundation
import LocalAuthentication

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
