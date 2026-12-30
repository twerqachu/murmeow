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

    // MARK: The web

    /// Ties a vault to the Passkey of the web version, made there once with the recovery code: the vault's key under that of
    /// the Passkey, and the other way round. See `Web/public/js/locks.js`.
    struct Link: Codable { var id: UUID; var key: Data; var master: Data }

    /// What the web version encrypts its notes with.
    static func master(_ l: Link, key: SymmetricKey) throws -> SymmetricKey {
        SymmetricKey(data: try AES.GCM.open(.init(combined: l.master), using: key, authenticating: Data("murmeow.master.1|\(l.id.uuidString)".utf8)))
    }

    /// "pumice:enc:v1:<nonce>:<text>", or with a key of its own where the note was shared: "pumice:enc:link:v1:<nonce>.<key>:<nonce>:<text>".
    static func open(web s: String, master: SymmetricKey) throws -> String {
        func open(_ nonce: Substring, _ sealed: Substring, _ key: SymmetricKey) throws -> Data {
            guard let n = Data(base64URL: nonce), let d = Data(base64URL: sealed) else { throw Failure.wrongCode }
            return try AES.GCM.open(.init(combined: n + d), using: key)
        }
        let p = s.split(separator: ":", omittingEmptySubsequences: false)
        if p.count == 5, s.hasPrefix("pumice:enc:v1:") { return String(decoding: try open(p[3], p[4], master), as: UTF8.self) }
        let w = p.count > 4 ? p[4].split(separator: ".") : []
        guard p.count == 7, w.count == 2, s.hasPrefix("pumice:enc:link:v1:") else { throw Failure.wrongCode }
        return String(decoding: try open(p[5], p[6], SymmetricKey(data: open(w[0], w[1], master))), as: UTF8.self)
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

private extension Data {
    init?(base64URL s: Substring) {
        let t = s.replacing("-", with: "+").replacing("_", with: "/")
        self.init(base64Encoded: t + String(repeating: "=", count: (4 - t.count % 4) % 4))
    }
}

/// A note encrypted in the web version. Here it is for reading: it stays a document of the shared database.
struct WebNote: Identifiable, Equatable {
    var id: String
    var modified: Date
    var body: String
    var title: String { NoteMarks.name(id) }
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
