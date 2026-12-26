import ImageIO
import SwiftUI

/// What tells one row of the list from another: the recording's picture, or the pattern its page shows until there is
/// one. Quieter than on the page and standing still, it fades out towards the text.
struct RecordingBackdrop: View {
    var recording: Recording
    @State private var art: Art?

    /// `isMask`: squares that take the colour of the ink. Otherwise a picture with colours of its own.
    final class Art { let image: CGImage, isMask: Bool; init(_ image: CGImage, isMask: Bool) { self.image = image; self.isMask = isMask } }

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
        .task(id: recording.pictureData) {
            let picture = recording.picture, id = recording.id, url = recording.pictureURL
            let key = "\(id) \(picture?.createdAt.timeIntervalSince1970 ?? 0)" as NSString
            if let ready = Self.cache.object(forKey: key) { art = ready; return }
            let made = await Task.detached(priority: .utility) { Self.make(picture, id, url) }.value
            guard let made, !Task.isCancelled else { return }
            Self.cache.setObject(made, forKey: key)
            withAnimation(Theme.slow) { art = made }
        }
    }

    nonisolated private static func make(_ picture: Picture?, _ id: UUID, _ url: URL) -> Art? {
        let across = SquareArt.across, down = SquareArt.down
        if let picture, picture.squares == nil {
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
