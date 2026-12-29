import SwiftUI

/// One memory: the chapter, the words it was told in, and questions that bring back more of it.
struct ChapterView: View {
    var ref: ChapterRef
    @Environment(AppModel.self) private var app
    @Environment(ProcessingCenter.self) private var processing
    @State private var asTold = false
    @State private var editing = false
    @State private var dating = false
    @State private var date = ""

    var body: some View {
        if let c = NotebookStore.shared.chapter(ref.recording, in: ref.notebook), let r = app.recording(ref.recording) {
            let stage = processing.stage(for: r.id)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: 8) {
                        Button { date = c.time; dating = true } label: { Text(c.time.isEmpty ? loc("Когда это было?") : c.time).eyebrow() }.buttonStyle(.plain)
                        Text(r.title).pageTitle()
                    }
                    if let stage { ShimmerText(text: stage.label).font(.subheadline) }
                    VStack(alignment: .leading, spacing: 16) {
                        Text(asTold ? r.transcript?.plainText ?? "" : c.text)
                            .font(.reading).lineSpacing(6).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 18) {
                            Button(asTold ? "Глава" : "Как рассказано") { withAnimation(Theme.motion) { asTold.toggle() } }
                            if !asTold { Button("Править") { editing = true } }
                            NavigationLink { RecordingPage(id: r.id) } label: { Text("Запись") }
                        }
                        .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 20) {
                        SectionTitle(title: loc("Вспомнить больше"), symbol: "")
                        if let q = c.openQuestions.first {
                            QuestionBlock(question: q, recording: r, notebook: ref.notebook).id(q.id).transition(.opacity)
                            if c.openQuestions.count > 1 { Text("И ещё \(c.openQuestions.count - 1)").font(.caption).foregroundStyle(.secondary) }
                        } else if stage == nil {
                            Text("Вопросов пока нет. Можно остановиться здесь или вспомнить что-то ещё.").foregroundStyle(.secondary)
                            Button("Спросить ещё") { processing.enqueue(r, .chapter) }.buttonStyle(.bordered)
                        }
                    }
                    let answered = c.questions.filter { $0.answer != nil }
                    if !answered.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            SectionTitle(title: loc("Ваши ответы"), symbol: "").padding(.bottom, 4)
                            ForEach(answered) { q in
                                if let id = q.answer, let a = app.recording(id) {
                                    NavigationLink { RecordingPage(id: id) } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(QuestionTranslations.shared.shown(q.text)).font(.subheadline).foregroundStyle(.secondary)
                                            Text(a.transcript?.plainText ?? processing.stage(for: id)?.label ?? loc("Не расшифровано")).lineLimit(3)
                                        }
                                        .multilineTextAlignment(.leading)
                                        .padding(.vertical, 12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(RowButtonStyle())
                                    Rectangle().fill(Theme.line).frame(height: 1)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 12)
                .padding(.bottom, 60)
                .pageColumn()
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
                .animation(Theme.motion, value: c)
            }
            .background { AuroraBackground() }
            .pageBar(r.title) {
                Menu {
                    Button { editing = true } label: { Label("Править текст", systemImage: "pencil") }
                    Button { rewrite(r) } label: { Label("Написать заново", systemImage: "arrow.clockwise") }.disabled(stage != nil)
                    Button { copyToClipboard(c.text) } label: { Label("Скопировать", systemImage: "doc.on.doc") }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel("Ещё")
            }
            .sheet(isPresented: $editing) { ChapterEditor(ref: ref, text: c.text) }
            .alert("Когда это было?", isPresented: $dating) {
                TextField("1987 или «в детстве»", text: $date)
                Button("Сохранить") {
                    let t = date.trimmingCharacters(in: .whitespacesAndNewlines)
                    NotebookStore.shared.changeChapter(r.id, in: ref.notebook) { $0.time = t; $0.year = LifeTime.find(t).year }
                }
                Button("Отмена", role: .cancel) {}
            } message: { Text("По году глава встанет на своё место в книге.") }
        } else {
            CatNotice("Главы больше нет")
        }
    }

    /// Hand-made changes go too: this is what was asked for.
    private func rewrite(_ r: Recording) {
        NotebookStore.shared.changeChapter(r.id, in: ref.notebook) { $0.text = ""; $0.isEdited = false }
        processing.enqueue(r, .chapter)
    }
}

private struct ChapterEditor: View {
    var ref: ChapterRef
    @State var text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button("Отмена") { dismiss() }.buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Сохранить") {
                    NotebookStore.shared.changeChapter(ref.recording, in: ref.notebook) { c in if c.text != text { c.text = text; c.isEdited = true } }
                    dismiss()
                }
                .buttonStyle(.ink)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            TextEditor(text: $text).font(.reading).lineSpacing(5).scrollContentBackground(.hidden)
            Text("После правки текст сам не меняется. Новые ответы добавятся в конец.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
        .background(Theme.paper.ignoresSafeArea())
        #if os(macOS)
        .frame(width: 620, height: 560)
        #endif
    }
}
