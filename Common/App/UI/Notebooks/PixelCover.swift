import SwiftUI

/// A notebook's cover, alive like the strip above the library: the picture breathes, the stars of its recordings glint.
/// While it is being made one watches it come out of the noise.
struct PixelCover: View {
    var cover: NotebookCover
    var stars: [UUID] = []
    /// Small copies in a list to choose from stand still.
    var isAlive = true
    var isForging = false
    var sketch: ImageEngine.Sketch?

    private struct Look: Hashable { var seed: Int; var drawn: [String]?; var isForging: Bool; var step: Double? }

    var body: some View {
        let n = NotebookCover.side
        PixelBoard(columns: n, rows: n, key: Look(seed: cover.seed, drawn: cover.drawn, isForging: isForging, step: isForging ? sketch?.done : nil), isBusy: isForging, isAlive: isAlive) { time in
            if isForging, let sketch { return PixelForge.levels(sketch, n, n, time) }
            return isForging ? PixelForge.clay(n, n, time, seed: cover.seed) : cover.frame(stars: stars, time: time)
        }
        .accessibilityElement()
        .accessibilityLabel(isForging ? loc("Обложка рисуется") : cover.subject.map { loc("Обложка: \($0)") } ?? (cover.drawn == nil ? loc("Обложка: узор") : loc("Обложка: свой рисунок")))
    }
}

/// The cover of a notebook as things stand: finished, being drawn, or about to be.
struct NotebookFace: View {
    var notebook: Notebook
    @Environment(AppModel.self) private var app
    @Environment(ProcessingCenter.self) private var processing

    var body: some View {
        let isNext = notebook.cover?.drawn == nil && app.canDrawCovers && NotebookCover.isDue(notebook) && processing.pictureErrors[notebook.id] == nil
        PixelCover(cover: notebook.face, stars: notebook.entries.map(\.recording), isForging: isNext || processing.stage(for: notebook.id) != nil, sketch: processing.sketches[notebook.id])
            // Opened past the shelf, it would wait for nobody.
            .task(id: isNext) { if isNext { app.dressNotebooks() } }
    }
}

extension Notebook {
    /// Until it has one of its own.
    var face: NotebookCover { cover ?? NotebookCover(seed: NotebookCover.seed(id)) }
}

/// One notebook on the shelf: a square, the words lie over the lower rows of the cover.
struct NotebookCard: View {
    var notebook: Notebook
    @Environment(ProcessingCenter.self) private var processing

    var body: some View {
        NotebookFace(notebook: notebook).overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 3) {
                Group {
                    if let stage = processing.stage(for: notebook.id) { Text(stage.label) } else { counts }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(notebook.name).font(.headline).lineLimit(2).multilineTextAlignment(.leading).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 28)
            // The squares fade out under the words, or a dark drawing would swallow them.
            .background { LinearGradient(stops: [.init(color: Theme.paper.opacity(0), location: 0), .init(color: Theme.paper.opacity(0.78), location: 0.5)], startPoint: .top, endPoint: .bottom) }
        }
        .glassCard(padding: 10)
    }

    /// Pictures instead of words; VoiceOver still says the words.
    @ViewBuilder private var counts: some View {
        let open = notebook.entries.reduce(0) { $0 + ($1.chapter?.openQuestions.count ?? 0) }
        let all = NotebookStore.shared.whole(notebook), inner = NotebookStore.shared.below(notebook.id).count
        let entries = all.entries.count, pages = all.isLife ? 0 : all.pageCount
        if entries + pages + inner == 0 {
            Text(notebook.countLabel)
        } else {
            HStack(spacing: 10) {
                if entries > 0 { count(entries, notebook.isLife ? "book" : "waveform") }
                if pages > 0 { count(pages, "note.text") }
                if inner > 0 { count(inner, "books.vertical") }
                if open > 0 { count(open, "questionmark.circle") }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(all.countLabel + (inner > 0 ? " · " + loc("\(inner) блокнотов") : "") + (open > 0 ? " · " + loc("\(open) вопросов") : ""))
        }
    }

    private func count(_ n: Int, _ symbol: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).imageScale(.small)
            Text(n, format: .number).monospacedDigit()
        }
    }
}

/// The last place on the shelf, as large as a notebook: makes a new one.
struct NewNotebookCard: View {
    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { Image(systemName: "plus").font(.system(size: 34, weight: .light)) }
            .glassCard(padding: 10)
    }
}
