import PhotosUI
import SwiftUI

/// The name and the cover of a notebook. The cover follows the recordings until another one is chosen here.
struct NotebookSettings: View {
    var ref: NotebookRef
    @Environment(AppModel.self) private var app
    @Environment(ProcessingCenter.self) private var processing
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var wish = ""
    @State private var isDrawing = false
    @State private var photo: PhotosPickerItem?
    @State private var problem: String?
    @State private var confirmDelete = false

    var body: some View {
        if let n = NotebookStore.shared[ref.id] {
            let cover = n.face, stage = processing.stage(for: n.id)
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    HStack {
                        Text("Настройки блокнота").font(.title3.weight(.semibold))
                        Spacer()
                        Button("Готово") { dismiss() }.buttonStyle(.ink).keyboardShortcut(.defaultAction)
                    }
                    TextField("Название", text: $name).textFieldStyle(.plain).font(.title3)
                        .padding(.bottom, 8)
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                    VStack(spacing: 14) {
                        NotebookFace(notebook: n).frame(width: 210)
                        if let stage { ShimmerText(text: stage.label).font(.caption) } else {
                            Text(cover.isChosen ? "Выбрана вами" : cover.drawn == nil ? "Узор, пока обложка не нарисована" : "Нарисована по записям").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            TextField("Что нарисовать? Например, маяк у моря", text: $wish).textFieldStyle(.plain).onSubmit(drawWish)
                            Button("Нарисовать", action: drawWish).buttonStyle(.ink).disabled(wish.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                        }
                        .padding(.bottom, 8)
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                        FlowLayout(spacing: 8) {
                            Button("Другая идея") { draw(.another) }.buttonStyle(.bordered)
                            if cover.isChosen { Button("По содержанию") { followContent(n) }.buttonStyle(.bordered) }
                        }
                        if !app.canDrawCovers, let m = app.models.descriptor(ModelCatalog.defaultImageID) {
                            Text("Рисует модель на устройстве. Сначала она скачается: \(m.sizeLabel).").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(stage != nil)
                    VStack(alignment: .leading, spacing: 14) {
                        SectionTitle(title: loc("Своя"), symbol: "")
                        FlowLayout(spacing: 8) {
                            Button("По квадратикам") { isDrawing = true }.buttonStyle(.bordered)
                            PhotosPicker(selection: $photo, matching: .images) { Text("Из фото") }.buttonStyle(.bordered)
                        }
                    }
                    .disabled(stage != nil)
                    if let text = problem ?? processing.pictureErrors[n.id] { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    Button("Удалить блокнот", role: .destructive) { confirmDelete = true }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .padding(24)
            }
            .background(Theme.paper.ignoresSafeArea())
            #if os(macOS)
            .frame(width: 520, height: 680)
            #endif
            .onAppear { name = n.name }
            .onChange(of: name) { _, new in
                let t = new.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { NotebookStore.shared.rename(n.id, to: t) }
            }
            .onChange(of: photo) { _, item in if let item { Task { await use(item) } } }
            .sheet(isPresented: $isDrawing) { CoverEditor(lines: cover.lines) { set(NotebookCover(seed: cover.seed, drawn: $0, isChosen: true)) } }
            .confirmationDialog("Удалить «\(n.name)»?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Удалить", role: .destructive) { dismiss(); NotebookStore.shared.delete(n.id) }
            } message: { Text(n.deletionNote) }
        }
    }

    private func set(_ c: NotebookCover) {
        problem = nil
        withAnimation(Theme.motion) { NotebookStore.shared.setCover(c, for: ref.id) }
    }

    private func draw(_ w: ProcessingCenter.CoverWish) {
        problem = nil
        processing.drawCover(ref.id, w)
    }

    private func drawWish() {
        let w = wish.trimmingCharacters(in: .whitespacesAndNewlines)
        guard w.count > 1 else { return }
        draw(.words(w))
        wish = ""
    }

    /// From now on it follows the recordings again.
    private func followContent(_ n: Notebook) {
        var c = n.face
        c.isChosen = false
        NotebookStore.shared.setCover(c, for: n.id)
        draw(.content)
    }

    private func use(_ item: PhotosPickerItem) async {
        defer { photo = nil }
        guard let data = try? await item.loadTransferable(type: Data.self), let source = CGImageSourceCreateWithData(data as CFData, nil),
              // A small upright copy is enough and spares the memory.
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 512, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary),
              let drawn = NotebookCover.squares(of: image) else { problem = loc("Из этого фото картинка не получилась. Лучше подойдёт один предмет на ровном фоне."); return }
        set(NotebookCover(seed: NotebookCover.seed(ref.id), drawn: drawn, isChosen: true))
    }
}

/// Squares to paint with a finger.
struct CoverEditor: View {
    @State var lines: [[Character]]
    var done: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var brush: Character = "#"
    @State private var past: [[[Character]]] = []
    /// Where the finger was; nil between two strokes.
    @State private var last: CGPoint?

    var body: some View {
        VStack(spacing: 22) {
            HStack {
                Button("Отмена") { dismiss() }.buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Сохранить") { done(lines.map { String($0) }); dismiss() }.buttonStyle(.ink).disabled(lines.allSatisfy { $0.allSatisfy { $0 == "." } })
            }
            GeometryReader { geo in
                let pitch = geo.size.width / CGFloat(NotebookCover.side)
                Canvas { ctx, _ in
                    for (y, line) in lines.enumerated() {
                        for (x, c) in line.enumerated() {
                            ctx.fill(Path(CGRect(x: CGFloat(x) * pitch, y: CGFloat(y) * pitch, width: pitch * 0.86, height: pitch * 0.86)), with: .color(Theme.ink.opacity(c == "#" ? 1 : c == "+" ? 0.45 : 0.09)))
                        }
                    }
                }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    if last == nil { past = past.suffix(30) + [lines] }
                    paint(from: last ?? g.location, to: g.location, pitch)
                    last = g.location
                }.onEnded { _ in last = nil })
            }
            .aspectRatio(1, contentMode: .fit)
            .accessibilityLabel("Поле для рисования")
            HStack(spacing: 10) {
                ForEach([("#", loc("Яркий")), ("+", loc("Тусклый")), (".", loc("Ластик"))] as [(Character, String)], id: \.0) { mark, title in
                    Button { brush = mark } label: {
                        RoundedRectangle(cornerRadius: 3).fill(Theme.ink.opacity(mark == "#" ? 1 : mark == "+" ? 0.45 : 0.09)).frame(width: 22, height: 22).padding(9)
                            .overlay { Circle().strokeBorder(brush == mark ? Theme.ink : .clear, lineWidth: 1.5) }
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .help(title)
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(brush == mark ? .isSelected : [])
                }
                Spacer()
                Button { if let l = past.popLast() { lines = l } } label: { Image(systemName: "arrow.uturn.backward") }.buttonStyle(RingButtonStyle(size: 36)).disabled(past.isEmpty).accessibilityLabel("Отменить").keyboardShortcut("z")
                Button { past = past.suffix(30) + [lines]; lines = .init(repeating: .init(repeating: ".", count: NotebookCover.side), count: NotebookCover.side) } label: { Image(systemName: "trash") }.buttonStyle(RingButtonStyle(size: 36)).accessibilityLabel("Очистить")
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .background(Theme.paper.ignoresSafeArea())
        .interactiveDismissDisabled()
        #if os(macOS)
        .frame(width: 440, height: 580)
        #endif
    }

    /// A quick finger skips squares: the whole way between two points is painted.
    private func paint(from a: CGPoint, to b: CGPoint, _ pitch: CGFloat) {
        let steps = max(1, Int(max(abs(b.x - a.x), abs(b.y - a.y)) / pitch * 2))
        for i in 0...steps {
            let k = CGFloat(i) / CGFloat(steps), x = Int(((a.x + (b.x - a.x) * k) / pitch).rounded(.down)), y = Int(((a.y + (b.y - a.y) * k) / pitch).rounded(.down))
            if lines.indices.contains(y), lines[y].indices.contains(x), lines[y][x] != brush { lines[y][x] = brush }
        }
    }
}
