import SwiftUI

/// The line above a recording's big title: where it came from, when, how long. Pictures instead of words where they say the same.
struct RecordingFacts: View {
    var recording: Recording

    var body: some View {
        // Large text moves the rest to a second line.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { origin; details }
            VStack(alignment: .leading, spacing: 6) {
                origin
                HStack(spacing: 14) { details }
            }
            VStack(alignment: .leading, spacing: 6) { origin; details }
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private var origin: some View {
        fact(source.symbol, date, says: "\(source.name), \(recording.createdAt.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: LibraryIndex.locale)))")
    }

    @ViewBuilder
    private var details: some View {
        if recording.hasAudio {
            fact("clock", TimeFormat.short(recording.duration), says: loc("Длительность \(TimeFormat.human(recording.duration))"))
        }
        if let t = recording.transcript {
            fact("text.alignleft", t.wordCount.formatted(.number.locale(LibraryIndex.locale)), says: loc("Слов: \(t.wordCount)"))
            fact("globe", SpeechLanguage.display(t.language), says: loc("Язык: \(SpeechLanguage.display(t.language))"))
        }
        if !recording.markers.isEmpty {
            fact("flag", "\(recording.markers.count)", says: loc("Отметок: \(recording.markers.count)"))
        }
    }

    private func fact(_ symbol: String, _ text: String, says: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).imageScale(.small)
            Text(text)
        }
        .fixedSize()
        .help(says)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(says)
    }

    private var source: (symbol: String, name: String) {
        switch recording.source {
        case .recorded: ("mic", loc("Записано здесь"))
        case .imported: ("square.and.arrow.down", loc("Импорт"))
        case .typed: ("keyboard", loc("Написано текстом"))
        }
    }

    /// The year only when it is not this one.
    private var date: String {
        let d = recording.createdAt
        let day = Calendar.current.isDate(d, equalTo: .now, toGranularity: .year)
            ? d.formatted(.dateTime.day().month(.abbreviated).locale(LibraryIndex.locale))
            : d.formatted(.dateTime.day().month(.abbreviated).year().locale(LibraryIndex.locale))
        return day + ", " + d.formatted(.dateTime.hour().minute().locale(LibraryIndex.locale))
    }
}
