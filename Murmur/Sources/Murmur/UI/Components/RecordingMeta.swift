import SwiftUI

/// The quiet line above a recording's title: age, length, tasks, importance and mood.
struct RecordingMeta: View {
    var date: Date
    var duration: Double?
    var tasks = 0
    /// 1…10, as the model rates it.
    var importance: Int?
    /// -1…1.
    var mood: Double?

    var body: some View {
        HStack(spacing: 12) {
            TimelineView(.everyMinute) { context in
                Text(RelativeAge.short(date, now: max(context.date, .now)))
            }
            .accessibilityLabel(date.formatted(date: .long, time: .shortened))
            if let duration {
                Text(TimeFormat.short(duration)).monospacedDigit()
                    .accessibilityLabel("Длительность \(TimeFormat.human(duration))")
            }
            if tasks > 0, Blocks.shared.tasks {
                HStack(spacing: 4) {
                    Image(systemName: "checklist").imageScale(.small)
                    Text("\(tasks)").monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Задач: \(tasks)")
            }
            if !StyleStore.shared.isHidden(.metrics) {
                if let importance { ImportanceIcon(level: ImportanceIcon.level(importance)) }
                if let mood { MoodIcon(score: mood) }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// Five rising bars; as many are inked as the recording is important.
struct ImportanceIcon: View {
    var level: Int

    /// The model's 1…10 as 1…5.
    static func level(_ importance: Int) -> Int { max(1, min(5, (importance + 1) / 2)) }

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(1...5, id: \.self) { i in
                Rectangle()
                    .fill(i <= level ? Color.primary.opacity(0.8) : Color.primary.opacity(0.18))
                    .frame(width: 2.5, height: 3 + CGFloat(i) * 1.8)
            }
        }
        .frame(height: 13, alignment: .bottom)
        .help("Важность \(level) из 5")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Важность \(level) из 5")
    }
}

/// A small cat whose mouth follows the mood in five steps.
struct MoodIcon: View {
    var score: Double

    private var step: Double {
        switch score {
        case ..<(-0.5): -1
        case ..<(-0.15): -0.5
        case ..<0.15: 0
        case ..<0.5: 0.5
        default: 1
        }
    }

    private var mouth: [String] {
        switch step {
        case -1: ["##...##", "#.###.#"]
        case -0.5: ["###..##", "##.####"]
        case 0: ["##...##", "#######"]
        case 0.5: ["####.##", "##..###"]
        default: ["#.###.#", "##...##"]
        }
    }

    var body: some View {
        PixelDrawing(rows: ["#.....#", "##...##", "#######", "#.###.#", "#######"] + mouth, ink: Color.primary.opacity(0.7))
            .frame(width: 14, height: 14)
            .help(Theme.sentimentLabel(score))
            .accessibilityElement()
            .accessibilityLabel("Тональность: \(Theme.sentimentLabel(score))")
    }
}
