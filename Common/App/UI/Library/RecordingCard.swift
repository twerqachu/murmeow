import SwiftUI

/// One row of a list of recordings: when, how long and the title, over a faint copy of its picture.
/// A third line appears only while something is being done with it or when that has failed.
struct RecordingCard: View {
    @Environment(ProcessingCenter.self) private var processing
    var recording: Recording
    /// From the text to the edge of the row; the picture goes all the way.
    var inset: CGFloat = 4

    var body: some View {
        FeedRow(title: recording.shownTitle, inset: inset) {
            KindIcon(symbol: "waveform", name: loc("Запись"))
            RecordingMeta(date: recording.createdAt, duration: recording.hasAudio ? recording.duration : nil)
            if recording.isFavorite {
                Image(systemName: "star.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Избранное")
            }
        } more: {
            Group {
                if let stage = processing.stage(for: recording.id) {
                    HStack(spacing: 8) {
                        ProgressRing(progress: stage.fraction).frame(width: 12, height: 12)
                        ShimmerText(text: stage.label)
                    }
                } else if let error = processing.errors[recording.id] {
                    Text(error).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            .font(.subheadline)
        } backdrop: {
            RecordingBackdrop(recording: recording)
        }
    }
}

/// Tells a recording from a note where they stand together.
struct KindIcon: View {
    var symbol: String
    var name: String

    var body: some View {
        Image(systemName: symbol).font(.footnote).imageScale(.small).foregroundStyle(.secondary).accessibilityLabel(name)
    }
}

/// One look for the rows of the recordings and of the notes.
struct FeedRow<Meta: View, More: View, Backdrop: View>: View {
    var title: String
    /// From the text to the edge of the row; the picture goes all the way.
    var inset: CGFloat = 4
    @ViewBuilder var meta: Meta
    @ViewBuilder var more: More
    @ViewBuilder var backdrop: Backdrop

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) { meta }
            Text(title)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            more
        }
        .padding(.vertical, 20)
        .padding(.horizontal, inset)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .background { if !StyleStore.shared.isHidden(.picture) { backdrop } }
    }
}
