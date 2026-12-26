import SwiftData
import SwiftUI

/// What is playing while its own page is closed: pause, open or put it away.
struct MiniPlayer: View {
    /// The recording whose page it is shown on.
    var page: UUID?
    @Environment(AppModel.self) private var app
    @Environment(AudioPlayer.self) private var player

    var body: some View {
        if player.isUnderWay, let id = player.recordingID, id != page, let rec = app.recording(id) {
            HStack(spacing: 12) {
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(RingButtonStyle(size: 34, filled: true))
                .accessibilityLabel(player.isPlaying ? "Пауза" : "Воспроизвести")

                Button { app.openRecording(id) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rec.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        Text("\(TimeFormat.short(player.currentTime)) из \(TimeFormat.short(player.duration))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Открыть запись")

                Button { player.stop() } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
                        .frame(width: 34, height: 34).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Остановить и убрать")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Theme.paper, in: PixelRect.card)
            .overlay(alignment: .bottomLeading) {
                GeometryReader { g in
                    Rectangle().fill(Theme.ink)
                        .frame(width: g.size.width * (player.duration > 0 ? player.currentTime / player.duration : 0), height: 1.5)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .clipShape(PixelRect.card)
                .allowsHitTesting(false)
            }
            .overlay(PixelRect.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke))
            .frame(maxWidth: 760)
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
            .transition(.opacity)
        }
    }
}

extension View {
    /// Per tab, so that it sits above the tab bar.
    func withMiniPlayer() -> some View { modifier(MiniPlayerBar()) }
}

private struct MiniPlayerBar: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(AudioPlayer.self) private var player

    func body(content: Content) -> some View {
        // The page of a recording puts it above its own player.
        let visible = player.isUnderWay && app.shownRecordings.isEmpty
        content
            // An inset around a navigation stack does not reach the pages pushed in it, margins do.
            .contentMargins(.bottom, visible ? 64 : 0, for: .scrollContent)
            .overlay(alignment: .bottom) { if visible { MiniPlayer() } }
    }
}

/// A recording opened from outside its list. A sheet, because bound navigation paths crash on macOS 26.
struct OpenedRecordingSheet: View {
    var id: UUID
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            page(id, isRoot: true)
                .navigationDestination(for: PersonRef.self) { PersonView(ref: $0) }
                .navigationDestination(for: UUID.self) { page($0) }
                #if os(macOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть", systemImage: "xmark") { dismiss() }
                    }
                }
                #endif
        }
        .withMiniPlayer()
        #if os(macOS)
        .frame(width: 720, height: 680)
        #endif
    }

    @ViewBuilder
    private func page(_ id: UUID, isRoot: Bool = false) -> some View {
        if let rec = app.recording(id) { RecordingDetailView(recording: rec, isRoot: isRoot) } else { CatNotice("Запись удалена") }
    }
}
