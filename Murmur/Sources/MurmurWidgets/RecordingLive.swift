import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct RecordingLive: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivity.self) { context in
            HStack(spacing: 14) {
                PixelDrawing(rows: context.state.since == nil ? CatPose.asleep() : CatPose(meow: true).sitting).frame(width: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.since == nil ? "Запись на паузе" : "Идёт запись").font(.subheadline).foregroundStyle(.secondary)
                    Clock(state: context.state).font(.title2.weight(.semibold))
                }
                Spacer()
                Toggle(state: context.state)
            }
            .padding(16)
            .widgetURL(WidgetLink.record)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { PixelDrawing(rows: CatPose(shut: context.state.since == nil).head).frame(width: 36).padding(.leading, 6) }
                DynamicIslandExpandedRegion(.center) { Clock(state: context.state).font(.title2.weight(.semibold)) }
                DynamicIslandExpandedRegion(.trailing) { Toggle(state: context.state) }
            } compactLeading: {
                Image(systemName: context.state.since == nil ? "pause.fill" : "mic.fill")
            } compactTrailing: {
                Clock(state: context.state).frame(maxWidth: 52)
            } minimal: {
                Image(systemName: context.state.since == nil ? "pause.fill" : "mic.fill")
            }
            .widgetURL(WidgetLink.record)
        }
    }

    private struct Clock: View {
        var state: RecordingActivity.ContentState
        var body: some View {
            Group {
                if let since = state.since { Text(timerInterval: since...since.addingTimeInterval(24 * 3600), countsDown: false) } else { Text(Words.length(state.elapsed)) }
            }
            .monospacedDigit()
        }
    }

    private struct Toggle: View {
        var state: RecordingActivity.ContentState
        var body: some View {
            Button(intent: ToggleRecordingIntent()) {
                Image(systemName: state.since == nil ? "mic.fill" : "pause.fill").font(.title3).frame(width: 44, height: 44)
            }
            .buttonStyle(.bordered).buttonBorderShape(.circle).tint(.primary)
            .accessibilityLabel(state.since == nil ? "Продолжить запись" : "Приостановить запись")
        }
    }
}
