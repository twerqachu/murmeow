#if os(iOS)
import ActivityKit
import AppIntents
import Foundation

/// Shows the recording under way outside the app.
@MainActor
final class LiveRecording {
    private var activity: ActivityKit.Activity<RecordingActivity>?

    /// One left by an app that was closed would count for ever.
    static func clear() {
        Task { for a in ActivityKit.Activity<RecordingActivity>.activities { await a.end(nil, dismissalPolicy: .immediate) } }
    }

    func show(_ state: AudioRecorder.State, elapsed: TimeInterval) {
        let content = ActivityContent(state: RecordingActivity.ContentState(since: state == .recording ? Date.now.addingTimeInterval(-elapsed) : nil, elapsed: elapsed), staleDate: nil)
        guard state != .idle else {
            let old = activity
            activity = nil
            Task { await old?.end(nil, dismissalPolicy: .immediate) }
            return
        }
        if let activity { Task { await activity.update(content) } } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            do { activity = try ActivityKit.Activity.request(attributes: RecordingActivity(), content: content) } catch { print("[Murmur] no live activity:", error) }
        }
    }
}

/// Said to Siri or found in Spotlight, without setting anything up.
struct MurmurShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartRecordingIntent(), phrases: ["Record in \(.applicationName)", "Start a \(.applicationName) note", "New note in \(.applicationName)"],
                    shortTitle: "Записать голос", systemImageName: "mic")
    }
}
#endif
