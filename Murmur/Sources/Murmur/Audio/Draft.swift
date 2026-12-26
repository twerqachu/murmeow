import AVFoundation
import Foundation

/// A recording from its first second until it is safe in the library: the sound and, next to it, what it is about.
/// What is found here at launch is a recording the app did not live to finish.
struct Draft: Codable, Equatable {
    var id = UUID()
    var started = Date()
    var ended: Date?
    var language = "auto"
    var duration = 0.0
    var markers: [Double] = []
    var waveform: [Float] = []
    /// What it answers, or the notebook it is told into.
    var reply: ReplyTarget?
    var notebook: UUID?

    static func audio(_ id: UUID) -> URL { FileStore.draftsDir.appending(path: "\(id.uuidString).aac") }
    private static func note(_ id: UUID) -> URL { FileStore.draftsDir.appending(path: "\(id.uuidString).json") }

    func save() throws { try JSONEncoder().encode(self).write(to: Self.note(id), options: .atomic) }

    func delete() {
        try? FileManager.default.removeItem(at: Self.audio(id))
        try? FileManager.default.removeItem(at: Self.note(id))
    }

    /// Everything left behind. The sound counts even when its description is lost.
    static func all() -> [Draft] {
        let files = (try? FileManager.default.contentsOfDirectory(at: FileStore.draftsDir, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files.filter { $0.pathExtension == "aac" }.compactMap { f in
            guard let id = UUID(uuidString: f.deletingPathExtension().lastPathComponent) else { return nil }
            if let d = (try? Data(contentsOf: note(id))).flatMap({ try? JSONDecoder().decode(Draft.self, from: $0) }) { return d }
            return Draft(id: id, started: (try? f.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now)
        }.sorted { $0.started < $1.started }
    }

    /// Length of a sound file; nil when it cannot be opened.
    static func length(_ url: URL) -> Double? {
        (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.fileFormat.sampleRate }
    }

    /// The same sound in the file the library keeps, without encoding it again. The original stays.
    static func pack(_ from: URL, to: URL) async throws -> Double {
        try? FileManager.default.removeItem(at: to)
        do {
            guard let s = AVAssetExportSession(asset: AVURLAsset(url: from), presetName: AVAssetExportPresetPassthrough) else { throw CocoaError(.fileReadUnknown) }
            try await s.export(to: to, as: .m4a)
            if let d = length(to), let whole = length(from), abs(d - whole) < 1 { return d }
        } catch { print("[Murmur] not packed as it is:", error) }
        return try await AudioImporter.importAudio(from: from, to: to).duration
    }
}
