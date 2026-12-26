import SwiftUI

/// Sentiment, importance and the psychologist / doctor / conversation-partner views.
struct InsightsSection: View {
    var recording: Recording

    var body: some View {
        if let a = recording.analysis {
            VStack(alignment: .leading, spacing: 22) {
                if !StyleStore.shared.isHidden(.metrics) {
                HStack(alignment: .top, spacing: 0) {
                    metric(title: loc("Тональность"), value: String(format: "%+.1f", a.sentiment.score),
                           caption: Theme.sentimentLabel(a.sentiment.score)) {
                        SentimentScale(score: a.sentiment.score)
                    }
                    Rectangle().fill(Theme.line).frame(width: 1).padding(.vertical, 4)
                    metric(title: loc("Важность"), value: "\(a.importance)/10",
                           caption: a.importance >= 8 ? loc("Очень важно") : a.importance >= 5 ? loc("Важно") : loc("Фоновое")) {
                        ImportanceScale(value: a.importance)
                    }
                }
                .glassCard(padding: 0)
                }

                let emotions = RecordingAnalysis.localized(a.sentiment.emotions, language: a.language)
                if !emotions.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(emotions, id: \.self) { Chip(text: $0) }
                    }
                }
                if a.perspectives.isEmpty {
                    Text("Взгляды специалистов отключены в настройках.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if !StyleStore.shared.isHidden(.perspectives) {
                    ForEach(a.perspectives) { p in
                        PerspectiveCard(perspective: p)
                    }
                }
            }
        } else {
            CallToAction(recording: recording, tint: Theme.ink)
        }
    }

    private func metric<V: View>(title: String, value: String, caption: String, @ViewBuilder scale: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).eyebrow()
            Text(value)
                .font(.system(size: 34, weight: .light).monospacedDigit())
                .contentTransition(.numericText())
            scale()
            Text(caption).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Horizontal −1…+1 rule with a tick that slides into place.
struct SentimentScale: View {
    var score: Double
    @State private var shown: Double = 0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.line).frame(height: 1)
                Rectangle().fill(Theme.line).frame(width: 1, height: 9).offset(x: w / 2)
                Rectangle().fill(Theme.ink).frame(width: 2, height: 14)
                    .offset(x: (shown + 1) / 2 * (w - 2))
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 14)
        .onAppear { withAnimation(Theme.slow.delay(0.1)) { shown = score } }
        .onChange(of: score) { _, v in withAnimation(Theme.slow) { shown = v } }
    }
}

/// Ten hairline ticks, the first `value` of them inked.
struct ImportanceScale: View {
    var value: Int
    @State private var shown = 0

    var body: some View {
        HStack(spacing: 4) {
            ForEach(1...10, id: \.self) { i in
                Rectangle()
                    .fill(i <= shown ? Theme.ink : Theme.line)
                    .frame(height: i <= shown ? 14 : 8)
            }
        }
        .frame(height: 14)
        .onAppear { withAnimation(Theme.slow.delay(0.1)) { shown = value } }
        .onChange(of: value) { _, v in withAnimation(Theme.slow) { shown = v } }
    }
}

struct PerspectiveCard: View {
    var perspective: RecordingAnalysis.Perspective
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(Theme.motion) { expanded.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: perspective.kind.symbol)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(perspective.kind.title).font(.headline)
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if expanded {
                LinkedText(perspective.text)
                    .font(.reading)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 28)
                    .transition(.opacity)
                if perspective.kind == .doctor {
                    Text("Не медицинская консультация. При симптомах обратитесь к врачу.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 28)
                }
            }
        }
        .glassCard()
    }

    private var subtitle: String {
        switch perspective.kind {
        case .psychologist: loc("Эмоции, стресс, потребности")
        case .doctor: loc("Здоровье и самочувствие")
        case .interlocutor: loc("Как это звучит и что ответить")
        }
    }
}
