#if DEBUG
import AVFoundation
import Foundation

/// `Murmur -MurmurBench <folder of wav> -MurmurBenchModels <whisperkit, gigaam or tinyasr folder> -MurmurBenchModel whisper-small [-MurmurBenchOnly clean,phone] [-MurmurBenchLanguage auto] -MurmurBenchOut out.json`
/// Runs the recordings of Training/eval/speech through the same code as a real recording and quits.
enum SpeechBench {
    private struct Row: Codable {
        struct Link: Codable { var heard, kind, name: String }
        var file, model, text, language: String
        var seconds, duration: Double
        var links: [Link]
        /// What would appear by itself on the recording's page.
        var entities: [String]
    }

    static func runIfAsked() async {
        let d = UserDefaults.standard
        guard let dir = d.string(forKey: "MurmurBench"), let models = d.string(forKey: "MurmurBenchModels"),
              let id = d.string(forKey: "MurmurBenchModel"), let out = d.string(forKey: "MurmurBenchOut") else { return }
        let only = d.string(forKey: "MurmurBenchOnly")?.split(separator: ",").map(String.init)
        let folder = URL(fileURLWithPath: models).appending(path: id)
        let engine: TranscriptionEngine = if id.hasPrefix("gigaam") {
            GigaAMEngine(modelFolder: folder, modelID: id, displayName: id)
        } else if id.hasPrefix("tinyasr") {
            TinyASREngine(packFolder: folder, commonFolder: folder, displayName: id)
        } else {
            WhisperKitEngine(modelFolder: folder, modelID: id, displayName: id)
        }
        let language = d.string(forKey: "MurmurBenchLanguage").flatMap(SpeechLanguage.init) ?? .ru
        var rows: [Row] = [], heard: [String: Transcript] = [:]
        let files = ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? [])
            .filter { f in f.pathExtension == "wav" && only.map { $0.contains { f.lastPathComponent.contains(".\($0).") } } ?? true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        // The first run also loads the model; it is not counted.
        if let f = files.first { _ = try? await engine.transcribe(audioURL: f, language: language) { _ in } }
        for f in files {
            let start = Date()
            let t = try? await engine.transcribe(audioURL: f, language: language) { _ in }
            heard[f.deletingPathExtension().lastPathComponent] = t
            let seconds = Date().timeIntervalSince(start)
            let audio = try? AVAudioFile(forReading: f)
            var row = Row(file: f.lastPathComponent, model: id, text: t?.plainText ?? "", language: t?.language ?? "", seconds: seconds,
                          duration: audio.map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0, links: [], entities: [])
            if let t, let model = EntityModel.shared {
                for s in t.segments {
                    let chars = Array(s.text)
                    row.links += EntityLinks.find(in: s.text, model: model, head: nil).map { .init(heard: String(chars[$0.range]), kind: $0.kind.rawValue, name: $0.name) }
                }
                row.entities = EntityFinder.entities(in: t, model: model, head: model.base).map { $0.entity.kind.rawValue + ":" + $0.entity.name }
            }
            rows.append(row)
        }
        // With the word timings, for `-MurmurEnglishBench … -MurmurBenchHeard`.
        if let p = d.string(forKey: "MurmurBenchTranscripts") { try? JSONEncoder().encode(heard).write(to: URL(fileURLWithPath: p)) }
        try? JSONEncoder().encode(rows).write(to: URL(fileURLWithPath: out))
        exit(0)
    }
}
#endif
