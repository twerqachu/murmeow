import CryptoKit
import Foundation
import Observation

/// A note opened to others by a link, on the user's own server. What the link shows is a copy made at that moment, sealed here.
/// The key is only in the link, after the "#", which browsers do not send, so the server keeps what it cannot read.
enum NoteShare {
    struct Page: Codable, Equatable { var title: String; var body: String; var pictures: [String: Data]? }
    struct Packet: Codable, Equatable { var version = 1; var note: Page; var linked: [Page] = [] }

    enum Failure: LocalizedError, Equatable {
        case noServer, tooLarge
        var errorDescription: String? {
            switch self {
            case .noServer: loc("Чтобы делиться ссылкой, подключите свой сервер")
            case .tooLarge: loc("Для ссылки слишком много: уберите часть картинок")
            }
        }
    }

    /// As much as the server takes at once.
    static let most = 3 * 1024 * 1024

    static func secret() -> Data { SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) } }

    private static func name(_ id: UUID) -> String { id.uuidString.lowercased() }

    static func seal(_ p: Packet, _ id: UUID, _ secret: Data) throws -> Data {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: .init(data: secret), salt: Data(name(id).utf8), info: Data("murmeow-share-1".utf8), outputByteCount: 32)
        return try AES.GCM.seal(JSONEncoder().encode(p), using: key, authenticating: Data("murmeow.share.1|\(name(id))".utf8)).combined!
    }

    /// What the server compares instead of the password. Made with the secret of the link, so the server cannot try words on it.
    static func proof(_ password: String, _ id: UUID, _ secret: Data) -> String {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: .init(data: Data(password.precomposedStringWithCanonicalMapping.utf8)), salt: secret, info: Data("murmeow-share-password-1|\(name(id))".utf8), outputByteCount: 32)
            .withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
    }

    static func link(_ address: URL, _ id: UUID, _ secret: Data) -> URL {
        let s = secret.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
        return URL(string: address.appending(path: "share.html").absoluteString + "#\(name(id)).\(s)")!
    }
}

/// The links the user has given out.
@MainActor
@Observable
final class ShareStore {
    static let shared = ShareStore(root: FileStore.root)

    struct Mine: Codable, Identifiable, Equatable {
        var id: UUID
        var note: UUID
        var created = Date.now
        /// To show the link again. Of a locked note it is not kept: it would open the note without Face ID.
        var secret: Data?
    }

    private(set) var mine: [Mine] = []
    /// What the server has. nil until it was asked.
    private(set) var there: [ServerPlace.Share]?
    @ObservationIgnored private let file: JSONFile<[Mine]>
    @ObservationIgnored var account: () -> ServerPlace.Account? = { FolderSync.server.account }

    init(root: URL) {
        file = JSONFile("shares.json", in: root)
        mine = file.load() ?? []
    }

    func link(_ m: Mine) -> URL? { m.secret.flatMap { s in account().map { NoteShare.link($0.address, m.id, s) } } }
    func links(to note: UUID) -> [Mine] { mine.filter { $0.note == note } }

    /// `seconds`: how long it works; `most`: how often it can be opened.
    func share(_ note: UUID, with linked: [UUID], in store: NotesStore, seconds: Double?, most: Int?, password: String) async throws -> URL {
        guard let a = account() else { throw NoteShare.Failure.noServer }
        guard let n = store[note], store.text(note) != nil else { throw NoteVault.Failure.needsCode }
        // Whatever was asked for, a locked note goes only when it is the one that is shared.
        let ids = [note] + linked.filter { store[$0]?.isLocked == false }
        var pages: [NoteShare.Page] = []
        for id in ids {
            guard let t = store.text(id) else { continue }
            var pictures: [String: Data] = [:]
            for p in NoteMarks.pictures(t.body) {
                let s = store.source(p, in: id)
                guard let d = await Self.small(s) else { throw NoteVault.Failure.noPicture }
                pictures[p.uuidString.lowercased()] = d
            }
            pages.append(.init(title: store.title(id), body: t.body, pictures: pictures.isEmpty ? nil : pictures))
        }
        let id = UUID(), secret = NoteShare.secret()
        let sealed = try NoteShare.seal(.init(note: pages[0], linked: Array(pages.dropFirst())), id, secret)
        guard sealed.count <= NoteShare.most else { throw NoteShare.Failure.tooLarge }
        struct Wish: Encodable { var data: Data, expires: Double?, most: Int?, proof: String? }
        let wish = Wish(data: sealed, expires: seconds.map { Date.now.timeIntervalSince1970 + $0 }, most: most, proof: password.isEmpty ? nil : NoteShare.proof(password, id, secret))
        _ = try await ServerPlace.ask(a, "PUT", "share", ["id": id.uuidString], JSONEncoder().encode(wish))
        mine.append(Mine(id: id, note: note, secret: n.isLocked ? nil : secret))
        file.save(mine)
        await look()
        return NoteShare.link(a.address, id, secret)
    }

    @concurrent private static func small(_ s: NotesStore.Source) async -> Data? { s.load().flatMap { NoteImage.jpeg($0, side: 1280, most: 600_000) } }

    /// Those that have ended go from the list here as well.
    @discardableResult
    func look() async -> Error? {
        guard let a = account() else { there = nil; return nil }
        do {
            let all = try JSONDecoder().decode([ServerPlace.Share].self, from: await ServerPlace.ask(a, "GET", "shares")), ids = Set(all.map(\.id))
            there = all
            // One being made at this moment is not there yet.
            let left = mine.filter { ids.contains($0.id) || $0.created > .now.addingTimeInterval(-60) }
            if left != mine { mine = left; file.save(mine) }
            return nil
        } catch { return error }
    }

    func close(_ id: UUID) async throws {
        guard let a = account() else { throw NoteShare.Failure.noServer }
        _ = try await ServerPlace.ask(a, "DELETE", "share", ["id": id.uuidString])
        mine.removeAll { $0.id == id }
        there?.removeAll { $0.id == id }
        file.save(mine)
    }

    /// The note was deleted or locked. What cannot be closed now stays in the list of links.
    func close(note: UUID) {
        for m in links(to: note) { Task { try? await close(m.id) } }
    }
}
