import Foundation

/// One word with timing, used for karaoke-style highlighting while playing.
struct TranscriptWord: Codable, Hashable {
    var text: String
    var start: Double
    var end: Double
    var confidence: Float?
}

struct TranscriptSegment: Codable, Hashable, Identifiable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String
    var speaker: String?
    var words: [TranscriptWord]?
}

/// A full transcription produced by one engine/model. Edits keep the same transcript
/// and flip `isEdited`; re-transcribing creates a new one and pushes the old into history.
struct Transcript: Codable, Hashable, Identifiable {
    var id = UUID()
    var createdAt = Date()
    var engineName: String
    var modelID: String
    var language: String
    var segments: [TranscriptSegment]
    var isEdited = false

    var plainText: String {
        segments.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    }

    /// Text with `[mm:ss]` stamps — what the LLM sees, so it can cite moments.
    var timestampedText: String {
        let talk = voices.count > 1
        return segments.map { "[\(TimeFormat.short($0.start))] " + (talk ? $0.speaker.map { $0 + ": " } ?? "" : "") + $0.text.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
    }

    /// Who speaks in it, in the order they begin.
    var voices: [String] {
        var seen = Set<String>()
        return segments.compactMap(\.speaker).filter { seen.insert($0).inserted }
    }

    var wordCount: Int {
        plainText.split(whereSeparator: { $0.isWhitespace }).count
    }
}

enum TimeFormat {
    static func short(_ t: Double) -> String {
        guard t.isFinite, t >= 0 else { return "0:00" }
        let s = Int(t.rounded(.down))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    static func precise(_ t: Double) -> String {
        guard t.isFinite, t >= 0 else { return "00:00,0" }
        let s = Int(t)
        let tenth = Int((t - Double(s)) * 10)
        return String(format: "%02d:%02d%@%d", s / 60, s % 60, UILanguage.locale.decimalSeparator ?? ".", tenth)
    }

    static func human(_ t: Double) -> String {
        let s = Int(t.rounded())
        if s < 60 { return loc("\(s) с") }
        if s < 3600 { return s % 60 > 0 ? loc("\(s / 60) мин \(s % 60) с") : loc("\(s / 60) мин") }
        return loc("\(s / 3600) ч \((s % 3600) / 60) мин")
    }
}
