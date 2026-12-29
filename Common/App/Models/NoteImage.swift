import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures for notes: small enough to travel, and without the place and the camera that a photo tells about.
enum NoteImage {
    static func isJPEG(_ d: Data) -> Bool { d.starts(with: [0xff, 0xd8, 0xff]) }

    static func image(_ d: Data, side: Int) -> CGImage? {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
    }

    /// nil when it is no picture.
    static func jpeg(_ d: Data, side: Int = 2048, most: Int = 2_000_000) -> Data? {
        for (scale, quality) in [(1.0, 0.8), (1, 0.6), (0.7, 0.6), (0.5, 0.5)] {
            guard let i = image(d, side: Int(Double(side) * scale)), let flat = onPaper(i) else { return nil }
            let out = NSMutableData()
            guard let to = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(to, flat, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(to) else { return nil }
            if out.length <= most { return out as Data }
        }
        return nil
    }

    /// JPEG has no transparency: a drawing on nothing would become a drawing on black.
    private static func onPaper(_ i: CGImage) -> CGImage? {
        guard let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: i.width, height: i.height)
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fill(all)
        c.draw(i, in: all)
        return c.makeImage()
    }
}
