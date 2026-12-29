import Compression
import Foundation

/// Unpacks a `.gz` file piece by piece, so that a large model never sits in memory.
enum Gunzip {
    /// Writes next to `target` first: a half-written file never gets the final name.
    static func unpack(_ url: URL, to target: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let bytes = try input.seekToEnd()
        guard bytes > 18 else { throw CocoaError(.fileReadCorruptFile) }
        try input.seek(toOffset: bytes - 4)
        let length = try input.readToEnd().map { $0.reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) } } ?? 0
        try input.seek(toOffset: 0)
        try input.seek(toOffset: UInt64(try header(input.read(upToCount: 4096) ?? Data())))

        let near = target.appendingPathExtension("new")
        FileManager.default.createFile(atPath: near.path, contents: nil)
        let output = try FileHandle(forWritingTo: near)
        var written: UInt32 = 0
        do {
            let filter = try OutputFilter(.decompress, using: .zlib) { data in
                guard let data else { return }
                written &+= UInt32(truncatingIfNeeded: data.count)
                try output.write(contentsOf: data)
            }
            while let piece = try input.read(upToCount: 1 << 20), !piece.isEmpty { try filter.write(piece) }
            try filter.finalize()
            try output.close()
            guard written == length else { throw CocoaError(.fileReadCorruptFile) }
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: near)
            throw error
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: near, to: target)
    }

    /// Where the packed data begins: after ten fixed bytes and whatever the flags announce.
    private static func header(_ d: Data) throws -> Int {
        let b = [UInt8](d)
        guard b.count > 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { throw CocoaError(.fileReadCorruptFile) }
        var i = 10
        if b[3] & 4 != 0 { i += 2 + Int(b[10]) + Int(b[11]) << 8 }
        for flag in [UInt8(8), 16] where b[3] & flag != 0 {
            guard i < b.count, let end = b[i...].firstIndex(of: 0) else { throw CocoaError(.fileReadCorruptFile) }
            i = end + 1
        }
        if b[3] & 2 != 0 { i += 2 }
        return i
    }
}
