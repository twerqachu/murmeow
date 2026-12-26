import SwiftUI

/// A recording opened from inside another page.
///
/// Links on pages name their destination themselves: `NavigationLink { RecordingPage(id: …) } label: { … }`.
/// A `NavigationLink(value:)` does nothing on a page that was opened by `navigationDestination(item:)`, as names and
/// notebooks are, and its page turns up only on the way back. Values are for the first page of a stack.
struct RecordingPage: View {
    var id: UUID
    @Environment(AppModel.self) private var app

    var body: some View {
        if let r = app.recording(id) { RecordingDetailView(recording: r) } else { CatNotice("Запись удалена") }
    }
}
