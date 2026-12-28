import SwiftUI

/// In the search: the way to a question about all recordings at once.
struct AskInvitation: View {
    /// What is typed into the search already.
    var query: String
    var notebook: UUID?
    @State private var open = false

    var body: some View {
        let words = query.trimmingCharacters(in: .whitespaces)
        Button { open = true } label: {
            HStack(spacing: 14) {
                PixelCat().frame(width: 34)
                Text(notebook != nil ? loc("Спросить этот блокнот") : words.isEmpty ? loc("Спросить обо всех записях") : loc("Спросить: «\(words)»")).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .glassCard(padding: 14)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $open) { AskView(question: words, notebook: notebook) }
    }
}

struct AskView: View {
    @State var question: String
    /// Only what lies in this notebook.
    var notebook: UUID?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var answer: LibraryAsker.Answer?
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    @FocusState private var focused: Bool

    private var trimmed: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .bottom, spacing: 10) {
                        TextField("Что я обещал на этой неделе?", text: $question, axis: .vertical)
                            .textFieldStyle(.plain).font(.title3).lineLimit(1...4).focused($focused).onSubmit(ask)
                        Button(action: ask) { Image(systemName: "arrow.up").font(.system(size: 15, weight: .medium)) }
                            .buttonStyle(RingButtonStyle(size: 40, filled: true)).disabled(trimmed.isEmpty || work != nil)
                            .accessibilityLabel("Спросить").keyboardShortcut(.return, modifiers: .command)
                    }
                    .padding(14)
                    .overlay { Theme.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke) }

                    if work != nil {
                        ShimmerText(text: app.processing.isPromptWaiting ? loc("Закончу с записью и отвечу") : notebook == nil ? loc("Читаю записи") : loc("Читаю блокнот"))
                    } else if let error {
                        ErrorCard(message: error, retry: ask)
                    } else if let answer {
                        result(answer)
                    } else {
                        Text(notebook == nil ? "Отвечаю только тем, что есть в записях, и показываю откуда." : "Отвечаю только тем, что есть в этом блокноте, и показываю откуда. Закрытые заметки не читаю.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(24)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.paper.ignoresSafeArea())
            .navigationTitle(notebook.flatMap { NotebookStore.shared[$0]?.name } ?? loc("Спросить"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
            .navigationDestination(for: UUID.self) { id in
                if let r = app.recording(id) { RecordingDetailView(recording: r) } else if NotesStore.shared[id] != nil { NoteView(ref: NoteRef(id: id)) } else { CatNotice("Запись удалена") }
            }
        }
        .onAppear { if trimmed.isEmpty { focused = true } else { ask() } }
        .onDisappear { work?.cancel() }
        #if os(macOS)
        .frame(width: 600, height: 620)
        #endif
    }

    @ViewBuilder
    private func result(_ a: LibraryAsker.Answer) -> some View {
        if let text = a.text {
            Text(text).font(.reading).lineSpacing(3).textSelection(.enabled)
        } else {
            Text(a.sources.isEmpty ? (notebook == nil ? "В записях об этом ничего нет." : "В этом блокноте об этом ничего нет.") : (notebook == nil ? "Прямого ответа в записях нет. Вот что похоже:" : "Прямого ответа здесь нет. Вот что похоже:")).font(.headline)
        }
        ForEach(a.sources) { s in
            HStack(alignment: .top, spacing: 12) {
                Text("\(s.id)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(.secondary).frame(width: 20, alignment: .leading)
                NavigationLink(value: s.recording) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(s.title) · \(s.date.formatted(.dateTime.day().month(.abbreviated).locale(UILanguage.locale)))").font(.caption.weight(.medium))
                        Text(s.text).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if let start = s.start, let r = app.recording(s.recording), r.hasAudio {
                    Button { app.player.seek(in: r.audioURL, to: start, autoplay: true) } label: { Image(systemName: "play").font(.caption) }
                        .buttonStyle(RingButtonStyle(size: 32)).accessibilityLabel("Слушать с этого места")
                }
            }
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }

    private func ask() {
        guard !trimmed.isEmpty, work == nil else { return }
        focused = false
        let q = trimmed
        (answer, error) = (nil, nil)
        work = Task {
            do {
                if let notebook {
                    // Deleted meanwhile, it has nothing to say.
                    if let n = NotebookStore.shared[notebook] { answer = try await app.ask(q, in: n) } else { answer = .init(text: nil, sources: []) }
                } else { answer = try await app.ask(q) }
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
            work = nil
        }
    }
}
