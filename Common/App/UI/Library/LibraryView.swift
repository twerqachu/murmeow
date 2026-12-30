import SwiftData
import SwiftUI

/// The feed: recordings and notes together, one of the two, or what is locked.
struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    /// How many rows are in the list; grows as its end comes into view.
    @State private var shown = Self.page
    private static let page = 20
    @State private var pull = PullState()
    @Namespace private var zoom
    /// The row whose buttons are out.
    @State private var swiped: UUID?
    @State private var deleting: Recording?
    @State private var deletingNote: Note?
    @State private var desk = NoteDesk()
    @State private var turn = TabTurn()
    @State private var place = ScrollPosition(edge: .top)
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    /// On a phone the rows reach the edges of the screen, past the margins of the page.
    private var margin: CGFloat { width == .compact ? 28 : 0 }
    #else
    private let margin: CGFloat = 0
    #endif
    private var row: RowShape { RowShape(margin: margin) }

    var body: some View {
        // Deliberately no bound `path`: on macOS 26 a bound NavigationStack inside a
        // sidebar-adaptable TabView crashes in NavigationColumnState.boundPathChange.
        @Bindable var app = app
        // Questions and answers are on the page of the recording they belong to, and in the search.
        let items = FeedItem.list(app.feed, recordings: app.feed == .notes || app.feed == .locked ? [] : recordings.mainLine, notes: app.feed == .recordings ? [] : NotesStore.shared.plain)
        NavigationStack {
            ScrollView {
                ActivityStrip(recordings: recordings, pull: pull)
                    .padding(.top, 4)
                VStack(alignment: .leading, spacing: 18) {
                    #if os(iOS)
                    // Whatever is new comes from the plus, where the thumb is.
                    FeedPicker(section: $app.feed)
                    #else
                    FeedPicker(section: $app.feed).frame(maxWidth: 320).frame(maxWidth: .infinity)
                    #endif
                    // The rows keep their own swipe; everywhere else it goes to the next section.
                    TabSwipe(items: FeedSection.allCases, selection: $app.feed, turn: turn) {
                        if app.feed != .recordings { NoteTroubles() }
                        if app.feed == .notes {
                            NoteTiles(desk: desk)
                        } else if app.feed != .locked {
                            ProfileInvitation(cat: !recordings.isEmpty)
                            ReminderInvitation()
                        }
                        if app.feed == .locked {
                            LockedNotes(desk: desk)
                        } else if !items.isEmpty {
                            list(items)
                        } else if app.feed == .notes {
                            NoNotes(desk: desk)
                        } else {
                            EmptyLibraryView()
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 12)
                .padding(.bottom, 40)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .scrollPosition($place)
            // On the squares and below a short list too.
            .turnsTabs(turn, items: FeedSection.allCases, selection: $app.feed)
            // Short lists can be pulled too.
            .scrollBounceBehavior(.always, axes: .vertical)
            .pixelRefresh(pull) { await app.refresh() }
            .onScrollPhaseChange { _, phase in if phase == .interacting { swiped = nil } }
            .deletesRecording($deleting)
            .deletesNote($deletingNote)
            // Another section is read from its beginning; left alone, the list holds on to the row it showed.
            .onChange(of: app.feed) { shown = Self.page; swiped = nil; place.scrollTo(edge: .top) }
            .onChange(of: app.wantsNote, initial: true) { if let kind = app.wantsNote { app.wantsNote = nil; desk.make(kind) } }
            // A note begun among the recordings would not be seen there on the way back.
            .onChange(of: desk.opened) { _, page in
                guard case .note(let ref) = page, ref.editing else { return }
                if NotesStore.shared[ref.id]?.isLocked == true { app.feed = .locked } else if app.feed == .recordings || app.feed == .locked { app.feed = .all }
            }
            #if DEBUG && os(macOS)
            .task { await PullRehearsal.run() }
            #endif
            .scrollEdgeEffectStyle(.soft, for: .top)
            .background { AuroraBackground() }
            .navigationTitle("Murmeow")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .toolbar {
                #if os(macOS)
                // Without a title nothing else pushes the buttons to the right.
                ToolbarSpacer(.flexible)
                ToolbarItemGroup(placement: .primaryAction) {
                    NewNoteMenu(desk: desk)
                    Button { app.showRecorder = true } label: { Label("Записать", systemImage: "mic") }.hotkey(.r) { app.showRecorder = true }
                    Button { app.showImporter = true } label: { Label("Импорт", systemImage: "square.and.arrow.down") }.hotkey(.i) { app.showImporter = true }
                }
                #endif
            }
            #if os(macOS)
            // The strip with the cat is the title here, as on the iPhone.
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            #endif
            .navigationDestination(for: PersonRef.self) { PersonView(ref: $0) }
            #if os(iOS)
            .opensPages(desk, zoom: zoom)
            #else
            .opensPages(desk)
            #endif
        }
        .dropDestination(for: URL.self) { urls, _ in
            Task { await app.importFiles(urls) }
            return true
        }
    }

    // MARK: List

    /// A page at a time.
    private func list(_ items: [FeedItem]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items.prefix(shown)) { item in
                switch item {
                case .recording(let rec):
                    RecordingLine(recording: rec, row: row, zoom: zoom, swiped: $swiped, deleting: $deleting) { desk.opened = .recording($0) }
                case .note(let note):
                    NoteLine(note: note, row: row, swiped: $swiped, deleting: $deletingNote) { desk.opened = .note(NoteRef(id: $0)) }
                }
            }
            if items.count > shown {
                // A new identity each time, so it asks again while it is still on screen.
                Color.clear.frame(height: 40).id(shown).onAppear { shown += Self.page }
            }
        }
        .padding(.horizontal, -margin)
        .animation(Theme.motion, value: items.first?.id)
    }
}

/// A recording's row with everything that can be done to it, and the line under it.
struct RecordingLine: View {
    var recording: Recording
    var row: RowShape
    /// Where the row grows into its page.
    var zoom: Namespace.ID
    /// The row whose buttons are out.
    @Binding var swiped: UUID?
    @Binding var deleting: Recording?
    /// The notebook it is shown in, to be taken out of.
    var notebook: UUID?
    var open: (UUID) -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        SwipeActions(id: recording.id, open: $swiped, leading: quick, trailing: [
            SwipeAction(title: loc("Удалить"), symbol: "trash") { deleting = recording },
            SwipeAction(title: loc("Поделиться"), symbol: "square.and.arrow.up", shares: recording)
        ], shape: row.shape) {
            Button { open(recording.id) } label: { RecordingCard(recording: recording, row: row) }
                .buttonStyle(TapRowStyle(row: row))
        }
        #if os(iOS)
        .matchedTransitionSource(id: recording.id, in: zoom)
        #endif
        .contextMenu {
            if let notebook {
                Button("Убрать из блокнота", systemImage: "minus.circle") { withAnimation(Theme.motion) { NotebookStore.shared.take(recording.id, from: notebook) } }
                Divider()
            }
            RecordingMenu(recording: recording)
        }
        row.line
    }

    /// The star is first for every row, so a long swipe always means the same.
    private var quick: [SwipeAction] {
        let rec = recording
        let star = SwipeAction(title: loc("Избранное"), symbol: rec.isFavorite ? "star.slash" : "star", spoken: rec.isFavorite ? loc("Убрать из избранного") : loc("В избранное")) {
            withAnimation(Theme.motion) { rec.isFavorite.toggle() }
            PixelStage.shared.show(rec.isFavorite ? .star : .unstar)
        }
        guard rec.hasAudio else { return [star] }
        let playing = app.player.isPlaying && app.player.loadedURL == rec.audioURL
        return [star, SwipeAction(title: playing ? loc("Пауза") : loc("Слушать"), symbol: playing ? "pause" : "play") { app.player.toggle(rec.audioURL) }]
    }
}

extension View {
    func deletesRecording(_ recording: Binding<Recording?>) -> some View { modifier(RecordingDeletion(recording: recording)) }
}

private struct RecordingDeletion: ViewModifier {
    @Binding var recording: Recording?
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.confirmationDialog("Удалить запись навсегда?", isPresented: Binding(get: { recording != nil }, set: { if !$0 { recording = nil } }), titleVisibility: .visible, presenting: recording) { rec in
            Button("Удалить", role: .destructive) { withAnimation(Theme.motion) { app.delete(rec) } }
        } message: { _ in
            Text("Аудио, текст и анализ будут удалены.")
        }
    }
}

/// Full-width row: whole area clickable, faint highlight on hover/press.
struct RowButtonStyle: ButtonStyle {
    /// How far the highlight goes past a row whose text begins at its very edge; 0 for those with an inset of their own.
    var reach: CGFloat = 10
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .background { Theme.card.fill(configuration.isPressed ? Theme.faint : hovering ? Theme.faint.opacity(0.6) : .clear).padding(.horizontal, -reach) }
            .onHover { hovering = $0 }
            .animation(Theme.motion, value: hovering)
    }
}

struct StatTile: View {
    var value: String
    var label: String
    var symbol: String
    var tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(tint.opacity(0.08)), in: .rect(cornerRadius: 22))
    }
}

/// Shared context menu for a recording.
struct RecordingMenu: View {
    @Environment(AppModel.self) private var app
    @Environment(ProcessingCenter.self) private var processing
    var recording: Recording

    var body: some View {
        Button {
            recording.isFavorite.toggle()
            PixelStage.shared.show(recording.isFavorite ? .star : .unstar)
        } label: {
            Label(recording.isFavorite ? "Убрать из избранного" : "В избранное", systemImage: recording.isFavorite ? "star.slash" : "star")
        }
        ShareLink(items: MarkdownExporter.exportFiles(for: recording, audio: true, markdown: true, transcript: false)) {
            Label("Поделиться", systemImage: "square.and.arrow.up")
        }
        if recording.transcriptData != nil {
            Button { PixelStage.shared.show(.spark); processing.enqueue(recording, .analyze) } label: { Label("Пересоздать анализ", systemImage: "sparkles") }
        } else {
            Button { processing.enqueue(recording, .full) } label: { Label("Транскрибировать", systemImage: "text.bubble") }
        }
        Divider()
        Button(role: .destructive) { app.delete(recording) } label: { Label("Удалить", systemImage: "trash") }
    }
}

struct EmptyLibraryView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PixelCat(whole: true).frame(width: 132)
            Text("Скажите что-нибудь")
                .font(.title2.weight(.semibold))
            Group {
                #if os(iOS)
                Text("Голосовые из Telegram или WhatsApp можно отправить сюда через «Поделиться».")
                #else
                Text("Голосовые из Telegram или WhatsApp можно отправить сюда через «Поделиться» или перетащить в окно.")
                #endif
            }
                .font(.body)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .frame(maxWidth: 460, alignment: .leading)
            HStack(spacing: 10) {
                Button { app.showRecorder = true } label: { Label("Записать", systemImage: "mic") }
                    .buttonStyle(.ink)
                Button { app.showImporter = true } label: { Label("Импортировать", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
