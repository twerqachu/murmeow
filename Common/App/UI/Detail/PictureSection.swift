import ImageIO
import SwiftUI

/// The main idea of the recording as a small drawing. It comes by itself; a button is there only while the drawing
/// model is not downloaded, or when the picture was taken away or did not work out.
struct PictureSection: View {
    var recording: Recording
    @Environment(ProcessingCenter.self) private var processing
    @Environment(ModelManager.self) private var models
    @State private var image: CGImage?

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    /// On a phone the picture takes the whole width of the screen, past the margins of the page.
    private var edgeToEdge: Bool { width == .compact }
    #else
    private let edgeToEdge = false
    #endif

    private var busy: Bool { processing.stage(for: recording.id) != nil }
    /// Waiting for a picture or making one, not anything else that is done with a recording.
    private var isDrawing: Bool {
        switch processing.stage(for: recording.id) {
        case .queued, .downloading, .analyzing(_, .draw, _): true
        default: false
        }
    }

    var body: some View {
        let picture = recording.picture
        VStack(alignment: .leading, spacing: 10) {
            drawing(picture)
            if let picture { controls(picture) }
            if let error = processing.pictureErrors[recording.id] {
                Text(error).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: [recording.id.uuidString, processing.drawsUnasked.description]) { processing.drawNext(recording) }
        .task(id: recording.pictureData) {
            let url = recording.pictureURL
            guard let p = recording.picture, p.squares == nil else { image = nil; return }
            let fresh = await Task.detached { Self.load(url) }.value
            if !Task.isCancelled { withAnimation(Theme.slow) { image = fresh } }
        }
    }

    private var invitation: String {
        guard let m = models.descriptor(ModelCatalog.defaultImageID), !models.isReady(m) else { return loc("Нарисовать") }
        return loc("Нарисовать · скачать \(m.sizeLabel)")
    }

    /// Nothing to press while the picture is on its way, or when there is too little text for one.
    private var needsAsking: Bool {
        !processing.drawsUnasked || recording.pictureData != nil || processing.pictureErrors[recording.id] != nil
    }

    private struct Look: Hashable { var made: Date?; var isDrawing: Bool; var step: Double? }

    @ViewBuilder private func drawing(_ picture: Picture?) -> some View {
        let sketch = processing.sketches[recording.id], working = isDrawing, across = SquareArt.across, down = SquareArt.down
        // Pictures in the other styles are files.
        let file = working ? nil : picture.flatMap { $0.squares == nil ? $0 : nil }
        let lit = working ? nil : picture?.squares.map(SquareArt.lit)
        let seed = NotebookCover.seed(recording.id)
        PixelBoard(columns: across, rows: down, key: Look(made: working ? nil : picture?.createdAt, isDrawing: working, step: working ? sketch?.done : nil), isBusy: working) { time in
            if working, let sketch { return PixelForge.levels(sketch, across, down, time) }
            guard let lit, lit.count == across * down else { return file != nil ? .init(repeating: 0, count: across * down) : PixelForge.clay(across, down, time, strength: working ? 1 : 0.4, seed: seed) }
            // The dimmer squares breathe, as on the covers.
            return lit.enumerated().map { i, v in v > 0 && v < 1 ? v + 0.07 * sin(time * 1.3 + 6.3 * PixelScene.noise(i % across, i / across, 50)) : v }
        }
        .overlay {
            if let image, let file {
                // Pictures made before were square; the frame shows their middle.
                Color.clear.overlay {
                    Image(decorative: image, scale: 1).resizable().interpolation(file.style == .pixel ? .none : .high).scaledToFill()
                }
                .clipShape(.rect(cornerRadius: edgeToEdge ? 0 : 14, style: .continuous))
                .transition(.opacity)
            }
        }
        .overlay {
            if picture == nil, !busy, needsAsking {
                Button { draw(.preferred, newScene: true) } label: { Label(invitation, systemImage: "paintbrush") }
                    .buttonStyle(.ink)
                    .transition(.opacity)
            }
        }
        .contentShape(.rect)
        .padding(.horizontal, edgeToEdge ? -28 : 0)
        .contextMenu {
            if picture != nil {
                ShareLink(item: recording.pictureURL) { Label("Поделиться", systemImage: "square.and.arrow.up") }
                Button(role: .destructive, action: remove) { Label("Удалить картинку", systemImage: "trash") }.disabled(busy)
            }
        }
        .accessibilityElement(children: picture == nil && !busy ? .contain : .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(working ? loc("Картинка рисуется") : picture.map { loc("Картинка к записи: \($0.scene)") } ?? "")
    }

    private func controls(_ picture: Picture) -> some View {
        HStack(spacing: 16) {
            Menu {
                ForEach(PictureStyle.allCases) { s in
                    Button { draw(s, newScene: false) } label: { Label(s.title, systemImage: s.symbol) }
                }
            } label: {
                Label(picture.style.title, systemImage: picture.style.symbol)
            }
            .menuStyle(.button)
            .accessibilityHint("Нарисовать то же самое в другом стиле")
            Button { draw(picture.style, newScene: true) } label: { Label("Другая идея", systemImage: "arrow.clockwise") }
        }
        .buttonStyle(.plain)
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .disabled(busy)
    }

    private func draw(_ style: PictureStyle, newScene: Bool) { processing.enqueue(recording, .picture(style, newScene: newScene)) }

    private func remove() {
        try? FileManager.default.removeItem(at: recording.pictureURL)
        withAnimation(Theme.motion) { recording.pictureData = Recording.noPicture }
    }

    nonisolated private static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
