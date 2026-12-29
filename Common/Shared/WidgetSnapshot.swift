import Foundation

/// What the widgets show. The app writes it into the App Group, the widget extension only reads it:
/// the library itself stays in the app's own container.
struct WidgetSnapshot: Codable, Equatable {
    struct Item: Codable, Equatable, Identifiable {
        var id: UUID
        var title: String
        var summary: String
        var date: Date
        var duration: Double
        var hasAudio: Bool
    }

    /// A reminder that was agreed to, or an open promise.
    struct Due: Codable, Equatable, Identifiable {
        var id: UUID
        var recording: UUID
        /// "Вы → Марина"; may be empty.
        var who: String
        var text: String
        var date: Date?
        /// Reminders name an hour, promises only a day.
        var hasTime: Bool
    }

    struct Playback: Codable, Equatable {
        var recording: UUID
        var title: String
        var isPlaying: Bool
        var position: Double
        var duration: Double
        var rate: Double
        /// When `position` was true.
        var at: Date

        /// From where to where a progress bar runs by itself while playing.
        var span: ClosedRange<Date> {
            let start = at.addingTimeInterval(-position / max(rate, 0.1))
            return start...start.addingTimeInterval(max(duration, 1) / max(rate, 0.1))
        }
    }

    var recent: [Item] = []
    var due: [Due] = []
    var playback: Playback?

    static let appGroupID = "group.app.murmeow.voice"

    private static var url: URL? {
        #if os(iOS)
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?.appending(path: "widgets.json")
        #else
        // On a Mac an unsigned group container brings up a privacy prompt, and there are no widgets there.
        nil
        #endif
    }

    static func load() -> WidgetSnapshot {
        guard let url, let data = try? Data(contentsOf: url) else { return .init() }
        return (try? JSONDecoder().decode(WidgetSnapshot.self, from: data)) ?? .init()
    }

    func save() {
        guard let url = Self.url, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Links from widgets into the app. The scheme is deliberately not registered: a widget reaches its own app
/// without that, and no web page can start a recording.
enum WidgetLink {
    static let record = URL(string: "murmur://record")!
    static func recording(_ id: UUID) -> URL { URL(string: "murmur://recording/\(id.uuidString)")! }

    static func recordingID(_ url: URL) -> UUID? {
        url.scheme == "murmur" && url.host() == "recording" ? UUID(uuidString: url.lastPathComponent) : nil
    }
}
