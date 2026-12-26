#if os(iOS)
import AppIntents
import Foundation

/// The intents are compiled into the app and the widget, but always run in the app, which fills these in at launch.
@MainActor
enum WidgetActions {
    static var togglePlayback: ((UUID?) -> Void)?
    static var record: (() -> Void)?
    static var toggleRecording: (() -> Void)?
}

/// Play or pause right from the widget, without opening the app.
struct TogglePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Воспроизвести или поставить на паузу"
    static let isDiscoverable = false

    @Parameter(title: "Запись") var recording: String?

    init() {}
    init(recording: UUID?) { self.recording = recording?.uuidString }

    @MainActor func perform() async throws -> some IntentResult {
        WidgetActions.togglePlayback?(recording.flatMap(UUID.init(uuidString:)))
        return .result()
    }
}

/// For Control Center, the Action button and Shortcuts.
struct StartRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Записать голос"
    static let description = IntentDescription("Открывает Murmeow и сразу начинает запись.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        WidgetActions.record?()
        return .result()
    }
}
#endif
