import SwiftUI

/// The pixel strip with a line under it that says in words what is being done.
struct ActivityStrip: View {
    var recordings: [Recording]
    var pull: PullState
    @Environment(AppModel.self) private var app

    var body: some View {
        let activity = app.activity { id in recordings.first { $0.id == id }?.title }
        VStack(alignment: .leading, spacing: 0) {
            if !StyleStore.shared.isHidden(.pixels) { PixelField(recordings: recordings, activity: activity, pull: pull) }
            if let activity {
                HStack(spacing: 8) {
                    Text(activity.title)
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .layoutPriority(1)
                    Text(activity.subject).foregroundStyle(.secondary).truncationMode(.tail)
                    Spacer(minLength: 0)
                    if activity.more > 0 { Text("ещё \(activity.more)").foregroundStyle(.secondary).layoutPriority(1) }
                }
                .font(.footnote)
                .lineLimit(1)
                .padding(.horizontal, 28)
                .padding(.top, 10)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.updatesFrequently)
                .transition(.opacity)
            }
        }
        .animation(Theme.motion, value: activity?.kind)
    }
}
