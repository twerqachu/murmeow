import Foundation

/// Local, append-only log of the user's reactions to what the model produced.
/// It is the training set for a future recommendation / ranking model and is already
/// used to leave out what was turned down before. Never leaves the device
/// unless the user exports it.
enum FeedbackLog {
    enum Signal: String, Codable {
        case useful, notUseful = "not_useful", done, undone, removed, added, answered
        var isPositive: Bool { [.useful, .done, .added, .answered].contains(self) }
        var isNegative: Bool { self == .notUseful || self == .removed }
    }

    struct Event: Codable {
        var ts: Date
        var recordingID: UUID
        var kind: ItemKind
        var text: String
        var signal: Signal
        var model: String?
        var language: String?
        var recordingTitle: String?
        /// Free-form extra context (e.g. entity type).
        var context: String?
    }

    static var url: URL { FileStore.root.appending(path: "feedback.jsonl") }

    private static let queue = DispatchQueue(label: "murmur.feedback")

    static func log(_ kind: ItemKind, _ text: String, _ signal: Signal, recording: Recording, context: String? = nil) {
        // Whether the task stood on the user's own words: advice and errands are judged apart (see `Taste`).
        let context = context ?? ([.action, .followUp].contains(kind) && recording.analysis?.quote(for: text) != nil ? Taste.quoted : nil)
        let e = Event(ts: .now, recordingID: recording.id, kind: kind, text: text, signal: signal,
                      model: recording.analysis?.modelName, language: recording.analysis?.language,
                      recordingTitle: recording.title, context: context)
        let shape: PixelShape = switch signal {
        case .useful: .heart
        case .notUseful: .sad
        case .done, .answered: .check
        case .undone, .removed: .pencil
        case .added: .tag
        }
        Task { @MainActor in PixelStage.shared.show(shape) }
        queue.async {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            guard var line = try? enc.encode(e) else { return }
            line.append(0x0A)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(line)
                try? h.close()
            } else {
                try? line.write(to: url)
            }
            Task { @MainActor in TasteStore.shared.reload() }
        }
    }

    static func events() -> [Event] {
        queue.sync {
            guard let data = try? Data(contentsOf: url) else { return [] }
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            return data.split(separator: 0x0A).compactMap { try? dec.decode(Event.self, from: Data($0)) }
        }
    }

    static var count: Int { events().count }

    static func clear() {
        queue.sync { try? FileManager.default.removeItem(at: url) }
        Task { @MainActor in TasteStore.shared.reload() }
    }

    // What the user disliked used to be quoted in the analysis prompt. A small model copies whatever stands there,
    // so old tasks came back in every new recording. Now the reactions are applied to the answer, never shown to the model.

    /// Tasks and follow-ups turned down, by the latest word on each.
    static func rejectedTasks() -> [String] {
        var latest: [String: Event] = [:]
        for e in events() where e.kind == .action || e.kind == .followUp { latest[CorrectionBook.key(e.text)] = e }
        return latest.values.filter(\.signal.isNegative).map(\.text)
    }
}
