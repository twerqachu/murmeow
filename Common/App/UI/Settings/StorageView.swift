import AuthenticationServices
import SwiftUI
import UniformTypeIdentifiers

/// The shared folder, the user's own server, the daily copies and files that could not be read.
struct StorageView: View {
    @Environment(AppModel.self) private var app
    @State private var choosing = false
    @State private var failed: [URL] = []
    @State private var copies: [URL] = []
    @State private var discarding: URL?
    private let sync = FolderSync.shared, server = FolderSync.server, drive = FolderSync.drive
    @Environment(\.webAuthenticationSession) private var browser
    @State private var signingIn = false
    @State private var driveTrouble: String?
    @State private var address = ""
    @State private var key = ""
    @State private var connecting = false
    @State private var trouble: String?

    var body: some View {
        Form {
            Section {
                if let name = sync.folderName {
                    LabeledContent("Папка", value: name)
                    SyncControls(sync: sync)
                    Button("Другая папка…") { choosing = true }
                    Button("Отключить") { sync.turnOff() }
                } else {
                    Button { choosing = true } label: { Label("Выбрать папку…", systemImage: "folder") }
                }
            } header: {
                Text("Синхронизация")
            } footer: {
                Text("Выберите одну и ту же папку на iPhone, iPad и Mac, например в iCloud Drive. Там будут звук, тексты, сводки в Markdown, блокноты, напоминания и заметки (закрытые — только зашифрованными); всё, что в папке, видно тем, у кого есть к ней доступ. Ответы из «О вас» попадут туда, только если включить это на каждом устройстве.")
            }

            if let client = GoogleAccount.clientID {
                Section {
                    if let who = drive.driveOwner {
                        LabeledContent("Аккаунт", value: who)
                        SyncControls(sync: drive)
                        if drive.error == GoogleAccount.Failure.again.errorDescription { Button("Войти снова") { signIn(client) }.disabled(signingIn) }
                        Button("Отключить") { drive.turnOff() }
                    } else {
                        Button { signIn(client) } label: { Label(signingIn ? "Подключаю…" : "Войти через Google", systemImage: "person.badge.key") }.disabled(signingIn)
                    }
                    if let driveTrouble { Label(driveTrouble, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
                } header: {
                    Text("Google Диск")
                } footer: {
                    Text("Войдите в один и тот же аккаунт на всех устройствах. В папке Murmeow на вашем Диске будут звук, тексты, анализ, блокноты, напоминания и заметки (закрытые — только зашифрованными). Других файлов на Диске Murmeow не видит.")
                }
            }

            NeonSection()

            Section {
                if let a = server.account {
                    LabeledContent("Адрес") { Text(a.address.absoluteString).textSelection(.enabled) }
                    SyncControls(sync: server)
                    NavigationLink { AccessView() } label: { Label("Доступ и ссылки", systemImage: "key") }
                    Link(destination: a.address) { Label("Открыть в браузере", systemImage: "arrow.up.right.square") }
                    Button("Отключить") { server.turnOff() }
                } else {
                    TextField("Адрес", text: $address, prompt: Text(verbatim: "https://notes.example.com"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    SecureField("Ключ или токен", text: $key)
                        .onSubmit(connect)
                    if let trouble { Label(trouble, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
                    Button(connecting ? "Подключаю…" : "Подключить", action: connect).disabled(connecting || address.isEmpty || key.isEmpty)
                }
            } header: {
                Text("Свой сервер")
            } footer: {
                Text("Записи хранятся в вашей базе Postgres и открываются в браузере. Подключите один и тот же сервер на всех устройствах. Туда уходят звук, тексты, анализ, блокноты, напоминания и заметки. Они не зашифрованы: их прочитает каждый, у кого есть ключ или доступ к базе. Закрытые заметки уходят только зашифрованными. Ключ нужен один раз: устройство получит свой токен, который можно отозвать.")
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
        .confirmationDialog("Удалить файл?", isPresented: .init(get: { discarding != nil }, set: { if !$0 { discarding = nil } }), titleVisibility: .visible, presenting: discarding) { f in
            Button("Удалить", role: .destructive) { try? FileManager.default.removeItem(at: f); look() }
        }
    }

    private func signIn(_ client: String) {
        (signingIn, driveTrouble) = (true, nil)
        Task {
            do {
                let a = GoogleAccount.Attempt(client: client)
                let back = try await browser.authenticate(using: a.url, callback: .customScheme(a.scheme), additionalHeaderFields: [:])
                try await drive.connect(client: client, refresh: a.finish(back))
                app.sync(drive)
            } catch ASWebAuthenticationSessionError.canceledLogin {} catch { driveTrouble = error.localizedDescription }
            signingIn = false
        }
    }

    private func connect() {
        guard !connecting else { return }
        (connecting, trouble) = (true, nil)
        Task {
            do {
                try await server.connect(address, key: key)
                key = ""
                app.sync(server)
            } catch { trouble = error.localizedDescription }
            connecting = false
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

/// How it stands with one of the places, and what can be done about it.
struct SyncControls: View {
    @Bindable var sync: FolderSync
    @Environment(AppModel.self) private var app
    @State private var asking = false

    var body: some View {
        if let last = sync.last { LabeledContent("Последний раз", value: last.formatted(.relative(presentation: .named).locale(UILanguage.locale))) }
        if let e = sync.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
        if sync.heldDeletions > 0 {
            Button("На другом устройстве удалено записей: \(sync.heldDeletions). Удалить и здесь…") { asking = true }
        }
        Toggle("Синхронизировать и «О вас»", isOn: $sync.takesProfile).onChange(of: sync.takesProfile) { _, on in if on { app.sync(sync) } }
        Button { app.sync(sync) } label: { Label(sync.isRunning ? "Синхронизирую…" : "Синхронизировать сейчас", systemImage: "arrow.triangle.2.circlepath") }.disabled(sync.isRunning)
            .confirmationDialog("Удалить записи и на этом устройстве?", isPresented: $asking, titleVisibility: .visible) {
                Button("Удалить", role: .destructive) { app.sync(sync, allowDeletions: true) }
            }
    }
}

/// The same place from the notes, which are what goes there.
struct NeonView: View {
    var body: some View {
        Form { NeonSection() }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background { AuroraBackground() }
            .navigationTitle("База Neon")
    }

    static var status: String {
        let n = FolderSync.neon
        if n.base == nil { return loc("Не подключена") }
        if n.isRunning { return loc("Синхронизирую…") }
        if let e = n.error { return e }
        return n.last.map { loc("Подключена · \($0.formatted(.relative(presentation: .named).locale(UILanguage.locale)))") } ?? loc("Подключена")
    }
}

struct NeonSection: View {
    @Environment(AppModel.self) private var app
    @State private var line = ""
    @State private var connecting = false
    @State private var trouble: String?
    private let neon = FolderSync.neon

    var body: some View {
        Section {
            if let a = neon.base {
                LabeledContent("База", value: a.name)
                LabeledContent("Адрес") { Text(a.host).textSelection(.enabled) }
                LabeledContent("Состояние", value: NeonView.status)
                SyncControls(sync: neon)
                Toggle("Тексты записей", isOn: Bindable(neon).takesTexts).onChange(of: neon.takesTexts) { if neon.base != nil { app.sync(neon) } }
                Button("Отключить") { neon.turnOff() }
            } else {
                SecureField("Строка подключения", text: $line, prompt: Text(verbatim: "postgresql://…neon.tech/…"))
                    .onSubmit(connect)
                if let trouble { Label(trouble, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
                Button(connecting ? "Подключаю…" : "Подключить", action: connect).disabled(connecting || line.isEmpty)
            }
        } header: {
            Text("База Neon")
        } footer: {
            Text("Заметки, блокноты и напоминания хранятся прямо в вашей базе Postgres, без сервера. Если в ней живёт Pumice, его документы станут заметками, а открытые заметки — документами Pumice: правка с любой стороны видна на другой. Закрытые заметки уходят только зашифрованными, а то, что зашифровал Pumice, Murmeow не трогает. Звук записей туда не попадает. Их тексты и итоги уходят, только если включить «Тексты записей»: в базе они лежат незашифрованными, как открытые заметки, и их можно читать в вебе. Когда выключаете, тексты из базы стираются; включается это на каждом устройстве отдельно. Строка подключения лежит в Связке ключей этого устройства.")
        }
    }

    private func connect() {
        guard !connecting else { return }
        (connecting, trouble) = (true, nil)
        Task {
            do {
                try await neon.connect(neon: line)
                line = ""
                app.sync(neon)
            } catch { trouble = error.localizedDescription }
            connecting = false
        }
    }
}
