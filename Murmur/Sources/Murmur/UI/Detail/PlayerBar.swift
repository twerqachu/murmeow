import SwiftUI

/// Bottom player: ink play button, line waveform you can scrub, rate toggle.
struct PlayerBar: View {
    var recording: Recording
    var tint: Color
    @Environment(AudioPlayer.self) private var player
    @State private var scrubbing: Double?

    private var progress: Double {
        if let scrubbing { return scrubbing }
        return isLoaded && player.duration > 0 ? player.currentTime / player.duration : 0
    }

    /// Another recording may be playing while this one is only being read.
    private var isLoaded: Bool { player.loadedURL == recording.audioURL }
    private var isPlaying: Bool { isLoaded && player.isPlaying }
    private var duration: Double { isLoaded ? player.duration : recording.duration }

    var body: some View {
        HStack(spacing: 14) {
            Button { player.toggle(recording.audioURL) } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(RingButtonStyle(size: 42, filled: true))
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(isPlaying ? "Пауза" : "Воспроизвести")

            Text(TimeFormat.short(progress * duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)

            GeometryReader { geo in
                WaveformBars(samples: recording.waveform.isEmpty ? Array(repeating: 0.2, count: 80) : recording.waveform,
                             progress: progress, isPlaying: isPlaying)
                    .overlay(alignment: .leading) { markers(width: geo.size.width) }
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { v in scrubbing = max(0, min(1, v.location.x / geo.size.width)) }
                            .onEnded { v in
                                let p = max(0, min(1, v.location.x / geo.size.width))
                                player.seek(in: recording.audioURL, to: p * duration)
                                scrubbing = nil
                            }
                    )
            }
            .frame(height: 38)

            Text(TimeFormat.short(duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)

            Button { player.cycleRate() } label: {
                Text(rateLabel)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 30)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .overlay(PixelRect.pill.strokeBorder(Theme.outline, lineWidth: Theme.stroke))
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.paper, in: PixelRect.card)
        .overlay(PixelRect.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke))
    }

    private var rateLabel: String {
        player.rate == 1 ? "1×" : String(format: "%g×", player.rate)
    }

    @ViewBuilder
    private func markers(width: CGFloat) -> some View {
        if duration > 0 {
            ForEach(Array(recording.markers.enumerated()), id: \.offset) { _, m in
                Rectangle()
                    .fill(Theme.ink)
                    .frame(width: 1, height: 38)
                    .offset(x: width * m / duration)
            }
        }
    }
}
