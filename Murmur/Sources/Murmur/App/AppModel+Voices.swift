import Foundation
import SwiftData

/// Recognising who speaks, so that it is asked once for each new voice and not for each recording.
extension AppModel {
    private var all: [Recording] { (try? context.fetch(FetchDescriptor<Recording>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? [] }

    /// Learns only from what the user said and from notes made with the microphone here, never from its own guesses.
    private func voiceBook(_ all: [Recording]) -> VoiceBook {
        let store = VoiceStore.shared
        return VoiceBook(all.compactMap { r in
            guard let p = store[r.id]?.print, !store.isGuessed(r.id) else { return nil }
            if r.speakerRaw != nil { return r.speaker.map { ($0, p) } }
            return r.source == .recorded && p.share >= 0.85 ? (.me, p) : nil
        })
    }

    /// Before the text: then promises and the analysis know from the start who "я" is.
    func listen(to rec: Recording) async {
        await hear(rec)
        recognise(rec, in: voiceBook(all), working: true)
        await VoiceReader.shared?.unload()
        askAboutVoice(rec)
    }

    private func hear(_ rec: Recording) async {
        let id = rec.id, url = rec.audioURL
        guard VoiceStore.shared[id] == nil, rec.source != .typed, FileManager.default.fileExists(atPath: url.path), let reader = VoiceReader.shared else { return }
        do { VoiceStore.shared.keep(try await reader.read(url), for: id) } catch { print("[Murmur] voice not read:", error) }
    }

    /// Recordings made before voices were told apart.
    func listenToAll() async {
        for r in all where VoiceStore.shared[r.id] == nil { await hear(r) }
        await VoiceReader.shared?.unload()
        recogniseVoices()
    }

    /// One answer settles every recording with the same voice.
    func recogniseVoices() {
        let all = all, book = voiceBook(all)
        for r in all { recognise(r, in: book, working: false) }
        rebuildVoiceQuestions()
    }

    private func recognise(_ rec: Recording, in book: VoiceBook, working: Bool) {
        let store = VoiceStore.shared
        guard rec.source == .imported, rec.speakerRaw == nil || store.isGuessed(rec.id), let entry = store[rec.id],
              case .known(let s) = book.verdict(entry.print), s != rec.speaker else { return }
        store.setGuessed(true, rec.id)
        apply(s, to: rec, working: working)
    }

    /// Recordings worth asking about: clear speech, nobody known, and one for each voice.
    func rebuildVoiceQuestions() {
        let all = all, book = voiceBook(all)
        var asked: [[Float]] = [], out = Set<UUID>()
        for r in all where r.speaker == nil {
            guard let p = VoiceStore.shared[r.id]?.print, book.verdict(p) == .new, let v = p.voices.first?.vector,
                  !asked.contains(where: { VoicePrint.likeness($0, v) >= VoiceBook.same }) else { continue }
            asked.append(v)
            out.insert(r.id)
        }
        if out != unknownVoices { unknownVoices = out; refreshGraph() }
    }

    /// A single new file whose voice nobody has named yet.
    private func askAboutVoice(_ rec: Recording) {
        rebuildVoiceQuestions()
        if justImported == rec.id, selectedRecordingID == rec.id, unknownVoices.contains(rec.id), Blocks.shared.questions, askingSpeaker == nil { askingSpeaker = rec }
        if justImported == rec.id { justImported = nil }
    }
}
