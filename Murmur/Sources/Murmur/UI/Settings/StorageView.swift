import AuthenticationServices
import SwiftUI
import UniformTypeIdentifiers

/// The shared folder, the user's own server, the daily copies and files that could not be read.
struct StorageView: View {
    @Environment(AppModel.self) private var app
    @State private var choosing = false
    @State private var confirmDeletions: FolderSync?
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
                    controls(sync)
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
                        controls(drive)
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

            Section {
                if let a = server.account {
                    LabeledContent("Адрес") { Text(a.address.absoluteString).textSelection(.enabled) }
                    controls(server)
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
        .confirmationDialog("Удалить записи и на этом устройстве?", isPresented: .init(get: { confirmDeletions != nil }, set: { if !$0 { confirmDeletions = nil } }), titleVisibility: .visible, presenting: confirmDeletions) { s in
            Button("Удалить", role: .destructive) { app.sync(s, allowDeletions: true) }
        }
        .confirmationDialog("Удалить файл?", isPresented: .init(get: { discarding != nil }, set: { if !$0 { discarding = nil } }), titleVisibility: .visible, presenting: discarding) { f in
            Button("Удалить", role: .destructive) { try? FileManager.default.removeItem(at: f); look() }
        }
    }

    @ViewBuilder private func controls(_ s: FolderSync) -> some View {
        @Bindable var s = s
        if let last = s.last { LabeledContent("Последний раз", value: last.formatted(.relative(presentation: .named).locale(UILanguage.locale))) }
        if let e = s.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
        if s.heldDeletions > 0 {
            Button("На другом устройстве удалено записей: \(s.heldDeletions). Удалить и здесь…") { confirmDeletions = s }
        }
        Toggle("Синхронизировать и «О вас»", isOn: $s.takesProfile).onChange(of: s.takesProfile) { _, on in if on { app.sync(s) } }
        Button { app.sync(s) } label: { Label(s.isRunning ? "Синхронизирую…" : "Синхронизировать сейчас", systemImage: "arrow.triangle.2.circlepath") }.disabled(s.isRunning)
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
