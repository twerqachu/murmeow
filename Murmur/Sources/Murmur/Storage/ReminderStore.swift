import Foundation
import Observation

/// Reminders, asked about and agreed to, on disk. What was turned down stays, so it is not asked about again.
@MainActor
@Observable
final class ReminderStore {
    static let shared = ReminderStore()
    private(set) var items: [Reminder] = []

    @ObservationIgnored private let file = JSONFile<[Reminder]>("reminders.json")

    private init() {
        if let saved = file.load() { items = saved }
    }

    subscript(id: UUID) -> Reminder? { items.first { $0.id == id } }

    /// Still waiting for an answer, unless their time has gone by.
    func asked(for recording: UUID? = nil) -> [Reminder] {
        items.filter { $0.status == .asked && $0.at > .now && (recording == nil || $0.recording == recording) }.sorted { $0.at < $1.at }
    }

    func upcoming(for recording: UUID? = nil) -> [Reminder] {
        items.filter { $0.status == .on && $0.at > .now && (recording == nil || $0.recording == recording) }.sorted { $0.at < $1.at }
    }

    func isOn(promise: UUID) -> Bool { items.contains { $0.promise == promise && $0.status == .on && $0.at > .now } }

    /// What was found in a recording replaces the questions not answered yet; answers stay.
    func offer(_ found: [Reminder], for recording: UUID) {
        let settled = items.filter { $0.recording == recording && $0.status != .asked }
        let known = Set(settled.map { CorrectionBook.key($0.quote) })
        items.removeAll { $0.recording == recording && $0.status == .asked }
        items += found.filter { !known.contains(CorrectionBook.key($0.quote)) }
        write()
        if !items.contains(where: { $0.recording == recording }) { FolderSync.shared.deleted(AppModel.reminderShelf, recording.uuidString) }
    }

    func save(_ r: Reminder) {
        if let i = items.firstIndex(where: { $0.id == r.id }) { items[i] = r } else { items.append(r) }
        write()
    }

    func setStatus(_ s: Reminder.Status, of id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].status != s else { return }
        items[i].status = s
        write()
    }

    func forget(_ recording: UUID) {
        guard items.contains(where: { $0.recording == recording }) else { return }
        items.removeAll { $0.recording == recording }
        write()
        FolderSync.shared.deleted(AppModel.reminderShelf, recording.uuidString)
    }

    // MARK: From another device

    var health: SyncShelf.Health { file.health }

    func adopt(_ r: [Reminder], for recording: UUID) {
        items.removeAll { $0.recording == recording }
        items += r
        write()
    }

    private func write() {
        file.save(items)
        FolderSync.shared.touched()
    }
}
