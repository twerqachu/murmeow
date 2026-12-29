import Foundation
import Observation

/// The user's answers about themselves, on disk. Leaves the device only for the shared folder, the user's own server or their Google Drive, and only when the user has asked for it.
@MainActor
@Observable
final class ProfileStore {
    static let shared = ProfileStore()
    private(set) var profile = UserProfile()
    /// The invitation on the main screen was closed.
    private(set) var declined = false

    private struct Saved: Codable { var profile: UserProfile; var declined: Bool }
    @ObservationIgnored private let file = JSONFile<Saved>("profile.json")

    private init() {
        if let s = file.load() { (profile, declined) = (s.profile, s.declined) }
    }

    /// `told`: by the user, and not by another device.
    func save(_ p: UserProfile, told: Bool = true) {
        profile = p.tidy
        write()
        guard told, FolderSync.all.contains(where: \.takesProfile) else { return }
        if profile.isEmpty { FolderSync.shared.deleted(AppModel.profileShelf, "me") }
        FolderSync.shared.touched()
    }

    var health: SyncShelf.Health { file.health }

    func decline() { declined = true; write() }

    /// People the user named are people, whatever the entity model thinks.
    var names: [String: EntityModel.Kind] {
        Dictionary(profile.people.map { (CorrectionBook.key($0.name), .person) }) { a, _ in a }
    }

    private func write() { file.save(Saved(profile: profile, declined: declined)) }
}
