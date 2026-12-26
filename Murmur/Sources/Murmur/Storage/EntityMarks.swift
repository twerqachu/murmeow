import Foundation
import Observation

/// What the user keeps at the top and what they put out of sight. Hiding deletes nothing.
@MainActor
@Observable
final class EntityMarks {
    enum Mark: String, Codable { case pinned, hidden }

    static let shared = EntityMarks()
    private(set) var all: [String: Mark] = [:]
    @ObservationIgnored private let file = JSONFile<[String: Mark]>("entity-marks.json")

    private init() {
        if let a = file.load() { all = a }
    }

    subscript(name: String) -> Mark? {
        get { all[CorrectionBook.key(name)] }
        set {
            all[CorrectionBook.key(name)] = newValue
            file.save(all)
        }
    }

    /// A pinned name stays pinned under the new one, and a merge keeps the mark of what is left.
    func rename(_ from: String, to: String) {
        guard CorrectionBook.key(from) != CorrectionBook.key(to), let m = self[from] else { return }
        if self[to] == nil, m == .pinned { self[to] = m }
        self[from] = nil
    }
}
