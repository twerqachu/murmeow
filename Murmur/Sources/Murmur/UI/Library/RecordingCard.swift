import SwiftUI

/// One row of a list of recordings: when, how long and the title, over a faint copy of its picture.
/// A third line appears only while something is being done with it or when that has failed.
struct RecordingCard: View {
    @Environment(ProcessingCenter.self) private var processing
    var recording: Recording
    /// From the text to the edge of the row; the picture goes all the way.
    var inset: CGFloat = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                RecordingMeta(date: recording.createdAt, duration: recording.hasAudio ? recording.duration : nil)
                if recording.isFavorite {
                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Избранное")
                }
            }

            Text(recording.shownTitle)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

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
        }
        .padding(.vertical, 20)
        .padding(.horizontal, inset)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .background { if !StyleStore.shared.isHidden(.picture) { RecordingBackdrop(recording: recording) } }
    }
}
