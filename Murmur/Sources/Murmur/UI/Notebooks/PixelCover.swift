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

/// One notebook on the shelf.
struct NotebookCard: View {
    var notebook: Notebook
    @Environment(ProcessingCenter.self) private var processing

    var body: some View {
        let open = notebook.entries.reduce(0) { $0 + ($1.chapter?.openQuestions.count ?? 0) }
        VStack(alignment: .leading, spacing: 12) {
            NotebookFace(notebook: notebook)
            VStack(alignment: .leading, spacing: 3) {
                Text(processing.stage(for: notebook.id)?.label ?? notebook.countLabel + (open > 0 ? " · " + loc("\(open) вопросов") : "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(notebook.name).font(.headline).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
        }
        .glassCard(padding: 14)
    }
}
