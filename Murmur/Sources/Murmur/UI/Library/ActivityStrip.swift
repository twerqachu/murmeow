import SwiftUI

/// The pixel strip says with pictures what is being done. In words it is said only to VoiceOver, under the pointer,
/// and to those who have switched the strip off.
struct ActivityStrip: View {
    var recordings: [Recording]
    var pull: PullState
    @Environment(AppModel.self) private var app

    var body: some View {
        let activity = app.activity { id in recordings.first { $0.id == id }?.title }
        VStack(alignment: .leading, spacing: 0) {
            if !StyleStore.shared.isHidden(.pixels) {
                PixelField(recordings: recordings, activity: activity, pull: pull)
                    .help(words(activity))
                    .overlay {
                        if let activity {
                            Color.clear.allowsHitTesting(false)
                                .accessibilityElement()
                                .accessibilityLabel(words(activity))
                                .accessibilityAddTraits(.updatesFrequently)
                        }
                    }
            } else if let activity {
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

    private func words(_ a: Activity?) -> String {
        guard let a else { return "" }
        return [a.title, a.subject, a.more > 0 ? loc("ещё \(a.more)") : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

extension ActivityStrip {
    /// On the iPhone the person stands in front of the squares; without them it keeps its own room.
    func underProfile() -> some View {
        #if os(iOS)
        frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
            .overlay(alignment: .topTrailing) {
                ProfileButton().buttonStyle(RingButtonStyle(size: 36))
                    .background { Circle().fill(Theme.paper).padding(-3) }
                    .padding(.trailing, 20)
                    .padding(.top, 5)
            }
        #else
        self
        #endif
    }
}
