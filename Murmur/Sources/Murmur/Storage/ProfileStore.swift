import Foundation
import Observation

/// The user's answers about themselves, on disk. Never leaves the device by itself.
@MainActor
@Observable
final class ProfileStore {
    static let shared = ProfileStore()
    private(set) var profile = UserProfile()
    /// The invitation on the main screen was closed.
    private(set) var declined = false

    private struct Saved: Codable { var profile: UserProfile; var declined: Bool }
    @ObservationIgnored private let url = FileStore.root.appending(path: "profile.json")

    private init() {
        if let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Saved.self, from: data) { (profile, declined) = (s.profile, s.declined) }
    }

    func save(_ p: UserProfile) { profile = p.tidy; write() }
    func decline() { declined = true; write() }

    /// People the user named are people, whatever the entity model thinks.
    var names: [String: EntityModel.Kind] {
        Dictionary(profile.people.map { (CorrectionBook.key($0.name), .person) }) { a, _ in a }
    }

    private func write() { try? JSONEncoder().encode(Saved(profile: profile, declined: declined)).write(to: url, options: .atomic) }
}
