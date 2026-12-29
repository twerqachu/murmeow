import SwiftUI

/// A recording opened from inside another page.
///
/// Links on pages name their destination themselves: `NavigationLink { RecordingPage(id: …) } label: { … }`.
/// A `NavigationLink(value:)` does nothing on a page that was opened by `navigationDestination(item:)`, as names and
/// notebooks are, and its page turns up only on the way back. On the Mac it does nothing even on the first page of the
/// feed, the notebooks and the search (seen on macOS 27): those lists open their pages by `navigationDestination(item:)`.
struct RecordingPage: View {
    var id: UUID
    @Environment(AppModel.self) private var app

    var body: some View {
        if let r = app.recording(id) { RecordingDetailView(recording: r) } else { CatNotice("Запись удалена") }
    }
}
