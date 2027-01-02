import SwiftUI

/// Bottom player: the system's buttons around a waveform of squares you can scrub.
struct PlayerBar: View {
    var recording: Recording
    var tint: Color
    @Environment(AudioPlayer.self) private var player
    @Environment(\.dynamicTypeSize) private var textSize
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
        Group {
            if textSize.isAccessibilitySize {
                // Large figures would leave nothing of the sound beside them.
                VStack(spacing: 10) {
                    wave
                    HStack(spacing: 14) { play; Spacer(minLength: 0); time(progress * duration); Text(verbatim: "/").font(.caption).foregroundStyle(.secondary); time(duration); Spacer(minLength: 0); rate }
                }
            } else {
                HStack(spacing: 14) { play; time(progress * duration, .trailing); wave; time(duration, .leading); rate }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.paper, in: Theme.card)
        .overlay(Theme.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke))
    }

    private var play: some View {
        Button { player.toggle(recording.audioURL) } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
        }
        .buttonStyle(RingButtonStyle(size: 42, filled: true))
        .keyboardShortcut(.space, modifiers: [])
        .hotkey(.p) { player.toggle(recording.audioURL) }
        .accessibilityLabel(isPlaying ? "Пауза" : "Воспроизвести")
    }

    /// Never in two lines; the width is kept while the figures change.
    private func time(_ seconds: Double, _ side: Alignment = .center) -> some View {
        Text(TimeFormat.short(seconds))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .frame(minWidth: 40, alignment: side)
    }

    private var wave: some View {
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
    }

    private var rate: some View {
        Button { player.cycleRate() } label: {
            Text(rateLabel)
                .font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 30)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .accessibilityLabel("Скорость")
        .accessibilityValue(rateLabel)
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
