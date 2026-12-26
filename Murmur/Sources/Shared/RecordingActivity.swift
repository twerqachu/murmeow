#if os(iOS)
import ActivityKit
import AppIntents
import Foundation

/// The recording under way, on the lock screen and in the Dynamic Island.
struct RecordingActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// The clock counts from here by itself; nil while paused.
        var since: Date?
        /// Shown while paused.
        var elapsed: TimeInterval
    }
}

/// Pause or go on without opening the app.
struct ToggleRecordingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Приостановить или продолжить запись"
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult {
        WidgetActions.toggleRecording?()
        return .result()
    }
}
#endif
