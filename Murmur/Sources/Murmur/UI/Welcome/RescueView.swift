import SwiftUI

/// Instead of an empty library when the real one does not open. Nothing here deletes anything.
struct RescueView: View {
    var error: String
    /// Opens the library once more.
    var reopen: () -> Void
    @State private var trouble: String?
    @State private var confirmEmpty = false
    private let copy = Backups.newest(in: FileStore.root)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PixelCat(whole: true, asleep: true).frame(width: 110)
                Text("Библиотека не открылась").font(.title2.weight(.semibold))
                Text("Записанный звук на месте. Пока библиотека не открыта, Murmeow ничего не записывает поверх неё.").foregroundStyle(.secondary)
                Text(error).font(.footnote.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Button("Попробовать ещё раз", action: reopen).buttonStyle(.ink)
                if let copy {
                    Button("Вернуть копию от \(copy.lastPathComponent)") { attempt { try Backups.restore(from: copy, in: FileStore.root) } }.buttonStyle(.bordered)
                    Text("Тексты и анализ будут как в тот день. Звук более новых записей вернётся в список без текста.").font(.footnote).foregroundStyle(.secondary)
                }
                Button("Собрать список заново из звука") { confirmEmpty = true }.buttonStyle(.bordered)
                if let trouble { Text(trouble).font(.footnote) }
            }
            .padding(28)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.paper.ignoresSafeArea())
        .confirmationDialog("Собрать список заново?", isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("Собрать заново") { attempt { try Backups.putAside(in: FileStore.root) } }
        } message: {
            Text("Нынешняя библиотека останется в папке Damaged. Тексты и анализ придётся сделать снова.")
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
            FolderSync.shared.startOver()
            UserDefaults.standard.set(true, forKey: AppModel.adoptKey)
            reopen()
        } catch { trouble = error.localizedDescription }
    }
}

extension AppModel {
    static let adoptKey = "library.adoptSound"

    /// After a rescue: sound without an entry in the list gets one.
    func adoptSound() {
        guard UserDefaults.standard.bool(forKey: Self.adoptKey) else { return }
        for dir in (try? FileManager.default.contentsOfDirectory(at: FileStore.recordingsDir, includingPropertiesForKeys: nil)) ?? [] {
            guard let id = UUID(uuidString: dir.lastPathComponent), recording(id) == nil else { continue }
            let url = dir.appending(path: "audio.m4a")
            guard let length = Draft.length(url), length > 0 else { continue }
            let date = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now
            context.insert(Recording(id: id, title: Recording.defaultTitle(for: date), createdAt: date, duration: length, source: .imported,
                                     waveform: (try? WaveformExtractor.bars(from: url, count: 96)) ?? [], requestedLanguage: UserDefaults.standard.string(forKey: Prefs.language) ?? "auto"))
        }
        do { try context.save(); UserDefaults.standard.set(false, forKey: Self.adoptKey) } catch { print("[Murmur] sound not adopted:", error) }
    }
}
