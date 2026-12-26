import Foundation
import Observation

/// The correction book on disk. Never leaves the device.
@MainActor
@Observable
final class CorrectionStore {
    static let shared = CorrectionStore()
    private(set) var book = CorrectionBook()

    @ObservationIgnored private let url = FileStore.root.appending(path: "corrections.json")

    private init() {
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(CorrectionBook.self, from: data) { book = saved }
    }

    func change(_ edit: (inout CorrectionBook) -> Void) {
        edit(&book)
        try? JSONEncoder().encode(book).write(to: url, options: .atomic)
    }
}
