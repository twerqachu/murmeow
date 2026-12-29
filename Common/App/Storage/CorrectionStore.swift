import Foundation
import Observation

/// The correction book on disk. Never leaves the device.
@MainActor
@Observable
final class CorrectionStore {
    static let shared = CorrectionStore()
    private(set) var book = CorrectionBook()

    @ObservationIgnored private let file = JSONFile<CorrectionBook>("corrections.json")

    private init() {
        if let saved = file.load() { book = saved }
    }

    func change(_ edit: (inout CorrectionBook) -> Void) {
        edit(&book)
        file.save(book)
    }
}
