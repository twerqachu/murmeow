import SwiftUI

/// What the first tab shows.
enum FeedSection: String, CaseIterable, Identifiable {
    case all, recordings, notes, locked
    var id: Self { self }

    var title: String {
        switch self {
        case .all: loc("Всё")
        case .recordings: loc("Записи")
        case .notes: loc("Заметки")
        case .locked: loc("Закрытые")
        }
    }
}

/// A row of the feed.
enum FeedItem: Identifiable {
    case recording(Recording), note(Note)

    var id: UUID {
        switch self {
        case .recording(let r): r.id
        case .note(let n): n.id
        }
    }

    /// A note stands where it was last written in.
    var date: Date {
        switch self {
        case .recording(let r): r.createdAt
        case .note(let n): n.modified
        }
    }

    /// Everything together goes by date alone, pinned notes too; among the notes the pinned ones come first.
    static func list(_ section: FeedSection, recordings: [Recording], notes: [Note]) -> [FeedItem] {
        switch section {
        case .all: (recordings.map(Self.recording) + notes.map(Self.note)).sorted { $0.date > $1.date }
        case .recordings: recordings.map(Self.recording)
        case .notes: notes.map(Self.note)
        // Behind the lock, see `LockedNotes`.
        case .locked: []
        }
    }
}

/// The system's switch between the sections.
struct FeedPicker: View {
    @Binding var section: FeedSection

    var body: some View {
        Picker("Раздел", selection: $section.animation(Theme.motion)) {
            ForEach(FeedSection.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.large)
        .sensoryFeedback(.selection, trigger: section)
        .hotkeys(FeedSection.allCases) { s in withAnimation(Theme.motion) { section = s } }
    }
}
