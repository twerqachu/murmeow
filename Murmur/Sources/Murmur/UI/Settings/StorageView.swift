import SwiftUI
import UniformTypeIdentifiers

/// The shared folder, the daily copies and files that could not be read.
struct StorageView: View {
    @Environment(AppModel.self) private var app
    @State private var choosing = false
    @State private var confirmDeletions = false
    @State private var failed: [URL] = []
    @State private var copies: [URL] = []
    @State private var discarding: URL?
    @Bindable private var sync = FolderSync.shared

    var body: some View {
        Form {
            Section {
                if let name = sync.folderName {
                    LabeledContent("Папка", value: name)
                    if let last = sync.last { LabeledContent("Последний раз", value: last.formatted(.relative(presentation: .named).locale(UILanguage.locale))) }
                    if let e = sync.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
                    if sync.heldDeletions > 0 {
                        Button("На другом устройстве удалено записей: \(sync.heldDeletions). Удалить и здесь…") { confirmDeletions = true }
                    }
                    Toggle("Синхронизировать и «О вас»", isOn: $sync.takesProfile).onChange(of: sync.takesProfile) { _, on in if on { app.syncFolder() } }
                    Button { app.syncFolder() } label: { Label(sync.isRunning ? "Синхронизирую…" : "Синхронизировать сейчас", systemImage: "arrow.triangle.2.circlepath") }.disabled(sync.isRunning)
                    Button("Другая папка…") { choosing = true }
                    Button("Отключить") { sync.turnOff() }
                } else {
                    Button { choosing = true } label: { Label("Выбрать папку…", systemImage: "folder") }
                }
            } header: {
                Text("Синхронизация")
            } footer: {
                Text("Выберите одну и ту же папку на iPhone, iPad и Mac, например в iCloud Drive. Там будут звук, тексты, сводки в Markdown, блокноты и напоминания; всё, что в папке, видно тем, у кого есть к ней доступ. Ответы из «О вас» попадут туда, только если включить это на каждом устройстве.")
            }

            Section {
                if copies.isEmpty { Text("Копий ещё нет").foregroundStyle(.secondary) }
                ForEach(copies, id: \.self) { Text($0.lastPathComponent).monospacedDigit() }
            } header: {
                Text("Копии библиотеки")
            } footer: {
                Text("Раз в день, последние пять. Если библиотека не откроется, Murmeow предложит вернуть копию. Звук в копии не входит.")
            }

            if !failed.isEmpty {
                Section {
                    ForEach(failed, id: \.self) { f in
                        HStack {
                            Text(f.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            ShareLink(item: f) { Image(systemName: "square.and.arrow.up") }.labelStyle(.iconOnly).buttonStyle(.plain)
                            Button { discarding = f } label: { Image(systemName: "trash") }.buttonStyle(.plain).accessibilityLabel("Удалить \(f.lastPathComponent)")
                        }
                    }
                    Button("Попробовать ещё раз") { Task { await retry() } }
                } header: {
                    Text("Не прочитались")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background { AuroraBackground(tint: Theme.indigo) }
        .navigationTitle("Хранение")
        .task { look() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { r in
            if case .success(let url) = r { sync.choose(url); app.syncFolder() }
        }
        .confirmationDialog("Удалить записи и на этом устройстве?", isPresented: $confirmDeletions, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { app.syncFolder(allowDeletions: true) }
        }
        .confirmationDialog("Удалить файл?", isPresented: .init(get: { discarding != nil }, set: { if !$0 { discarding = nil } }), titleVisibility: .visible, presenting: discarding) { f in
            Button("Удалить", role: .destructive) { try? FileManager.default.removeItem(at: f); look() }
        }
    }

    private func look() {
        failed = (try? FileManager.default.contentsOfDirectory(at: FileStore.failedDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        copies = Backups.days(in: FileStore.root.appending(path: Backups.folder))
    }

    private func retry() async {
        let bad = Set(await app.importFiles(failed))
        for f in failed where !bad.contains(f) { try? FileManager.default.removeItem(at: f) }
        look()
    }
}
