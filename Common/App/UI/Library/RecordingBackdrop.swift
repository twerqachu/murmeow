import ImageIO
import SwiftUI

/// What tells one row of the list from another: the recording's picture, or the pattern its page shows until there is
/// one. Quieter than on the page and standing still, it fades out towards the text.
struct RecordingBackdrop: View {
    var recording: Recording

    var body: some View {
        let picture = recording.picture, id = recording.id, url = recording.pictureURL
        RowBackdrop(key: "\(id) \(picture?.createdAt.timeIntervalSince1970 ?? 0)") { RowBackdrop.make(picture, id, url) }
    }
}

/// The same behind a note: its first picture, or a pattern of its own.
struct NoteBackdrop: View {
    var note: Note

    var body: some View {
        let store = NotesStore.shared, id = note.id
        // Of a locked one nothing is shown.
        let first = note.isLocked ? nil : note.pictures?.first, source = first.map { store.source($0, in: id) }
        // A picture that has not come from the other device yet is looked for again when something arrives.
        RowBackdrop(key: "\(id) \(first.map { "\($0) \(store.arrivals)" } ?? "")") {
            source?.load().flatMap { NoteImage.image($0, side: 640) }.map { RowBackdrop.Art($0, isMask: false) } ?? RowBackdrop.make(nil, id, nil)
        }
    }
}

struct RowBackdrop: View {
    /// Changes with the picture.
    var key: String
    var draw: @Sendable () -> Art?
    @State private var art: Art?

    /// `isMask`: squares that take the colour of the ink. Otherwise a picture with colours of its own.
    final class Art: Sendable { let image: CGImage, isMask: Bool; init(_ image: CGImage, isMask: Bool) { self.image = image; self.isMask = isMask } }

    private static let cache: NSCache<NSString, Art> = { let c = NSCache<NSString, Art>(); c.countLimit = 80; return c }()

    var body: some View {
        GeometryReader { g in
            // Narrower than a wide row, or only a thin strip of the picture would be seen.
            let width = min(g.size.width, g.size.height * 2.6)
            if let art {
                Image(decorative: art.image, scale: 1)
                    .renderingMode(art.isMask ? .template : .original)
                    .resizable()
                    .scaledToFill()
                    .foregroundStyle(Theme.ink)
                    .frame(width: width, height: g.size.height)
                    .clipped()
                    .opacity(art.isMask ? 0.3 : 0.4)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.6)], startPoint: .leading, endPoint: .trailing))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: key) {
            let key = key as NSString, draw = draw
            if let ready = Self.cache.object(forKey: key) { art = ready; return }
            let made = await Task.detached(priority: .utility) { draw() }.value
            guard let made, !Task.isCancelled else { return }
            Self.cache.setObject(made, forKey: key)
            withAnimation(Theme.slow) { art = made }
        }
    }

    nonisolated static func make(_ picture: Picture?, _ id: UUID, _ url: URL?) -> Art? {
        let across = SquareArt.across, down = SquareArt.down
        if let picture, let url, picture.squares == nil {
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 640] as CFDictionary
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) { return Art(image, isMask: false) }
        }
        let drawn = picture?.squares.map(SquareArt.lit)
        let levels = drawn.flatMap { $0.count == across * down ? $0 : nil } ?? PixelForge.clay(across, down, 0, seed: NotebookCover.seed(id))
        return mask(levels, across, down).map { Art($0, isMask: true) }
    }

    /// Squares with the same gaps as on `PixelBoard`, as transparency.
    nonisolated private static func mask(_ levels: [Double], _ columns: Int, _ rows: Int, cell: Int = 5) -> CGImage? {
        guard let c = CGContext(data: nil, width: columns * cell, height: rows * cell, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        for (i, level) in levels.enumerated() where level > 0.02 {
            c.setFillColor(red: 0, green: 0, blue: 0, alpha: min(1, level))
            c.fill(CGRect(x: i % columns * cell, y: (rows - 1 - i / columns) * cell, width: cell - 1, height: cell - 1))
        }
        return c.makeImage()
    }
}
