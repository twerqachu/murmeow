import SwiftUI

/// Opens one note to whoever has the link, for as long as the user says.
struct ShareNoteSheet: View {
    var note: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var time = Time.week
    @State private var most = 0
    @State private var password = ""
    @State private var withLinked = false
    @State private var isBusy = false
    @State private var trouble: String?
    @State private var made: URL?

    enum Time: CaseIterable {
        case hour, day, week, month, always
        var seconds: Double? {
            switch self { case .hour: 3600; case .day: 86_400; case .week: 7 * 86_400; case .month: 30 * 86_400; case .always: nil }
        }
        var title: String {
            switch self { case .hour: loc("Час"); case .day: loc("День"); case .week: loc("Неделю"); case .month: loc("30 дней"); case .always: loc("Пока не закрою") }
        }
    }

    /// Only plain ones: a locked note never goes along with another.
    private var linked: [UUID] {
        let store = NotesStore.shared
        var seen: Set<UUID> = [note]
        return NoteMarks.links(store.text(note)?.body ?? "").compactMap { store.resolve($0.target) }.filter { store[$0]?.isLocked == false && seen.insert($0).inserted }
    }

    var body: some View {
        let store = NotesStore.shared, shares = ShareStore.shared
        NavigationStack {
            Form {
                if let made {
                    Section {
                        Text(verbatim: made.absoluteString).font(.footnote).fontDesign(.monospaced).textSelection(.enabled)
                        ShareLink(item: made) { Label("Отправить", systemImage: "square.and.arrow.up") }
                        Button("Скопировать", systemImage: "doc.on.doc") { Secrets.copy(link: made) }
                    } header: { Text("Ссылка готова") } footer: {
                        if store[note]?.isLocked == true { Text("Ключ есть только в этой ссылке. Больше она не покажется: из закрытой заметки мы её не храним.") } else { Text("Ключ есть только в этой ссылке, сервер прочитать заметку не может.") }
                    }
                } else if FolderSync.server.account == nil {
                    Section {
                        NavigationLink("Подключить свой сервер") { StorageView() }
                    } footer: { Text("Страницу по ссылке отдаёт ваш сервер. Без него ссылку открыть негде.") }
                } else {
                    Section {
                        Picker("Работает", selection: $time) { ForEach(Time.allCases, id: \.self) { Text($0.title).tag($0) } }
                        Picker("Открытий", selection: $most) {
                            Text("Сколько угодно").tag(0)
                            ForEach([1, 5, 25], id: \.self) { Text(verbatim: "\($0)").tag($0) }
                        }
                        SecureField("Пароль, если нужен", text: $password)
                    } footer: {
                        if store[note]?.isLocked == true { Text("Это закрытая заметка. Её прочитает каждый, у кого окажется ссылка, поэтому лучше одно открытие и пароль, отправленный отдельно.") } else { Text("По ссылке видна копия заметки, какой она была в эту минуту. Правки в неё не попадут.") }
                    }
                    if !linked.isEmpty {
                        Section {
                            Toggle("Вместе со связанными заметками", isOn: $withLinked)
                            if withLinked { ForEach(linked, id: \.self) { Text(store.title($0)).foregroundStyle(.secondary) } }
                        }
                    }
                    Section {
                        Button(isBusy ? "Создаю…" : "Создать ссылку", action: make).disabled(isBusy)
                        if let trouble { Label(trouble, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
                    }
                }
                let mine = shares.links(to: note)
                if !mine.isEmpty { Section("Уже открыто") { ForEach(mine) { m in ShareRow(share: shares.there?.first { $0.id == m.id }, mine: m) { trouble = $0 } } } }
            }
            .formStyle(.grouped)
            .navigationTitle(store.title(note))
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            .task { if let e = await shares.look() { trouble = e.localizedDescription } }
            .task { if store[note]?.isLocked == true { (time, most) = (.day, 1) } }
        }
        #if os(macOS)
        .frame(width: 480, height: 560)
        #endif
        .coversSecrets()
    }

    private func make() {
        (isBusy, trouble) = (true, nil)
        Task {
            do { made = try await ShareStore.shared.share(note, with: withLinked ? linked : [], in: .shared, seconds: time.seconds, most: most == 0 ? nil : most, password: password) } catch { trouble = error.localizedDescription }
            isBusy = false
        }
    }
}

private struct ShareRow: View {
    var share: ServerPlace.Share?
    var mine: ShareStore.Mine?
    var failed: (String) -> Void

    var body: some View {
        let store = NotesStore.shared
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(mine.map { m in store[m.note] == nil ? loc("Заметка удалена") : store.text(m.note) == nil ? loc("Закрытая заметка") : store.title(m.note) } ?? loc("С другого устройства"))
                if let share { Text(Self.about(share)).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            if let m = mine, let url = ShareStore.shared.link(m) { ShareLink(item: url) { Label("Отправить", systemImage: "square.and.arrow.up") }.labelStyle(.iconOnly).buttonStyle(.borderless) }
            Button("Закрыть", role: .destructive) {
                guard let id = share?.id ?? mine?.id else { return }
                Task { do { try await ShareStore.shared.close(id) } catch { failed(error.localizedDescription) } }
            }
            .buttonStyle(.borderless)
        }
    }

    private static func about(_ s: ServerPlace.Share) -> String {
        var out = [s.most.map { loc("Открыта \(s.views) из \($0)") } ?? loc("Открыта раз: \(s.views)")]
        if let d = ServerPlace.date(s.expires) { out.append(loc("открыта до \(d.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: UILanguage.locale)))")) }
        if s.password { out.append(loc("с паролем")) }
        return out.joined(separator: " · ")
    }
}

/// Who may ask the server, and what is open to others.
struct AccessView: View {
    @State private var tokens: [ServerPlace.Token] = []
    @State private var trouble: String?
    @State private var leaving: ServerPlace.Token?

    var body: some View {
        let shares = ShareStore.shared
        Form {
            if let trouble { Section { Label(trouble, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) } }
            Section {
                ForEach(tokens) { t in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: t.name)
                            Text(about(t)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if !t.mine { Button("Отозвать", role: .destructive) { leaving = t }.buttonStyle(.borderless) }
                    }
                }
            } header: { Text("Устройства и токены") } footer: {
                Text("У каждого устройства свой токен. Отзовите его, если устройство потеряно: синхронизация на нём остановится, но то, что уже скачано, останется. Токены для своих программ, в том числе только для чтения, создаются на странице сервера.")
            }
            Section {
                let there = shares.there ?? []
                if there.isEmpty { Text("Ничего не открыто").foregroundStyle(.secondary) }
                ForEach(there) { s in ShareRow(share: s, mine: shares.mine.first { $0.id == s.id }) { trouble = $0 } }
            } header: { Text("Открытые ссылки") } footer: { Text("Всё остальное без токена недоступно.") }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background { AuroraBackground() }
        .navigationTitle("Доступ и ссылки")
        .task { await look() }
        .refreshable { await look() }
        .confirmationDialog("Отозвать доступ?", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }), titleVisibility: .visible, presenting: leaving) { t in
            Button("Отозвать", role: .destructive) { revoke(t) }
        } message: { Text(verbatim: $0.name) }
    }

    private func about(_ t: ServerPlace.Token) -> String {
        [t.mine ? loc("Это устройство") : nil, t.rights == "read" ? loc("Только чтение") : loc("Полный доступ"),
         ServerPlace.date(t.used).map { loc("был \($0.formatted(.relative(presentation: .named).locale(UILanguage.locale)))") }].compactMap(\.self).joined(separator: " · ")
    }

    private func look() async {
        guard let a = FolderSync.server.account else { return }
        do {
            tokens = try JSONDecoder().decode([ServerPlace.Token].self, from: await ServerPlace.ask(a, "GET", "tokens"))
            trouble = await ShareStore.shared.look()?.localizedDescription
        } catch { trouble = error.localizedDescription }
    }

    private func revoke(_ t: ServerPlace.Token) {
        guard let a = FolderSync.server.account else { return }
        Task {
            do { _ = try await ServerPlace.ask(a, "DELETE", "token", ["id": t.id.uuidString]) } catch { trouble = error.localizedDescription }
            await look()
        }
    }
}
