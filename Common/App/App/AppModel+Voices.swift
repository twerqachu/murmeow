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

    // MARK: Who says what

    /// Only when more than one person was heard: for a note to oneself there is nothing to tell apart.
    func tellApart(_ rec: Recording, _ t: Transcript) async -> Transcript {
        guard let p = VoiceStore.shared[rec.id]?.print, p.voices.count > 1, p.voices[1].seconds >= 8 || p.share < 0.75 else { return t }
        defer { Task { await VoiceReader.shared?.unload() } }
        return (try? await labelled(t, rec) { _ in }) ?? t
    }

    /// Asked for by hand, whatever the first impression was.
    func splitVoices(_ rec: Recording) async {
        guard splitting[rec.id] == nil, let t = rec.transcript else { return }
        let id = rec.id
        splitting[id] = 0
        defer { splitting[id] = nil }
        do {
            let new = try await labelled(t, rec) { p in Task { @MainActor in if self.splitting[id] != nil { self.splitting[id] = p } } }
            await VoiceReader.shared?.unload()
            // It may have been edited or deleted meanwhile.
            guard let rec = recording(id), rec.transcript == t else { return }
            guard new.voices.count > 1 else { toast = loc("Слышу только один голос"); return }
            rec.transcript = new
            try? context.save()
        } catch {
            print("[Murmur] voices not told apart:", error)
            toast = loc("Не удалось различить голоса")
        }
    }

    private func labelled(_ t: Transcript, _ rec: Recording, _ progress: @escaping @Sendable (Double) -> Void) async throws -> Transcript {
        guard let turns = try await VoiceReader.shared?.turns(rec.audioURL, progress: progress), turns.voices.count > 1 else { return t }
        let book = voiceBook(all.filter { $0.id != rec.id })
        var used = Set<String>(), n = 0
        let names = turns.voices.map { v -> String in
            let known: String? = switch book.whose(v) { case .me?: VoiceTurns.me; case .person(let p)?: p; default: nil }
            if let known, used.insert(known).inserted { return known }
            n += 1
            return loc("Голос \(n)")
        }
        return turns.label(t, names)
    }

    func nameVoice(_ old: String, _ new: String, in rec: Recording) {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != old, var t = rec.transcript else { return }
        for i in t.segments.indices where t.segments[i].speaker == old { t.segments[i].speaker = new }
        rec.transcript = t
        if new != VoiceTurns.me { CorrectionStore.shared.change { $0.welcome(.entity, new) } }
        try? context.save()
    }
}
