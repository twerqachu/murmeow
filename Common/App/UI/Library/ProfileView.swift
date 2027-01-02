import SwiftData
import SwiftUI

/// "Кто вы?": five short questions, any of which can be skipped, then what was understood.
struct ProfileView: View {
    @Environment(AppModel.self) private var app
    @Environment(ProcessingCenter.self) private var processing
    @Environment(\.dismiss) private var dismiss
    @Query private var recordings: [Recording]

    /// Opened to answer one question: closes after it.
    var start: Step?

    init(start: Step? = nil) {
        self.start = start
        _step = State(initialValue: start ?? (ProfileStore.shared.profile.isEmpty ? .name : nil))
        _single = State(initialValue: start != nil)
    }

    enum Step: Int, CaseIterable {
        case name, work, people, focus, tone
        var question: String {
            switch self {
            case .name: loc("Как вас зовут?")
            case .work: loc("Чем вы занимаетесь?")
            case .people: loc("Кто для вас важен?")
            case .focus: loc("Что для вас сейчас главное?")
            case .tone: loc("Как с вами говорить?")
            }
        }
        var why: String {
            switch self {
            case .name: loc("Если в голосовом назовут это имя, Murmeow поймёт, что говорят о вас.")
            case .work: loc("Психолог, доктор и собеседник учтут это в своих отзывах.")
            case .people: loc("Имя и кто это. Murmeow не придётся гадать.")
            case .focus: loc("Цель, проект или забота. Murmeow вспомнит о ней, когда речь в записи зайдёт об этом.")
            case .tone: loc("Этим тоном напишут психолог, доктор и собеседник.")
            }
        }
        var label: String {
            switch self {
            case .name: loc("Имя")
            case .work: loc("Занятие")
            case .people: loc("Люди")
            case .focus: loc(.init("profile.focus", defaultValue: "Главное"))
            case .tone: loc("Тон")
            }
        }

        /// What is known, empty when nothing is.
        func value(_ p: UserProfile) -> String {
            switch self {
            case .name: [p.name, p.form?.title ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
            case .work: (p.occupations.map(ProfileView.shown) + [p.work]).filter { !$0.isEmpty }.joined(separator: ", ")
            case .people: p.people.map { $0.role.isEmpty ? $0.name : "\($0.name) — \($0.role)" }.joined(separator: "\n")
            case .focus: p.focus
            case .tone: p.tone?.title ?? ""
            }
        }
    }

    @State private var draft = ProfileStore.shared.profile
    /// nil shows what is known.
    @State private var step: Step?
    /// Opened from the summary: goes back there instead of on to the next question.
    @State private var single: Bool
    @State private var queued = false
    @State private var forgetting = false

    private static let occupations = ["Работаю в компании", "Своё дело", "Фриланс", "Учусь", "Дом и семья", "Сейчас не работаю"]
    /// Kept in Russian whatever the interface speaks, so that another language does not lose the choice.
    fileprivate static func shown(_ occupation: String) -> String {
        switch occupation {
        case "Работаю в компании": loc("Работаю в компании")
        case "Своё дело": loc("Своё дело")
        case "Фриланс": loc("Фриланс")
        case "Учусь": loc("Учусь")
        case "Дом и семья": loc("Дом и семья")
        case "Сейчас не работаю": loc("Сейчас не работаю")
        default: occupation
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("О вас").eyebrow()
                Spacer()
                Button { save(); dismiss() } label: { Image(systemName: "xmark").font(.caption) }
                    .buttonStyle(RingButtonStyle(size: 32))
                    .accessibilityLabel("Закрыть")
            }
            .padding(.bottom, 20)
            if let step { asking(step) } else { summary }
        }
        .padding(24)
        .frame(maxWidth: 560, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity)
        .background(Theme.paper)
        #if os(macOS)
        .frame(width: 520, height: 560)
        #endif
        .onDisappear(perform: save)
        // Answers from another device; what is being typed here stays.
        .onChange(of: ProfileStore.shared.profile) { was, now in if draft.tidy == was { draft = now } }
    }

    // MARK: Questions

    private func asking(_ s: Step) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if !single {
                HStack(spacing: 3) {
                    ForEach(Step.allCases, id: \.self) { i in
                        Rectangle().fill(i.rawValue <= s.rawValue ? Theme.ink : Theme.line).frame(height: 5)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Вопрос \(s.rawValue + 1) из \(Step.allCases.count)")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(s.question).font(.title2.weight(.semibold))
                        Text(s.why).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    answer(s)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(1)
            }
            .scrollBounceBehavior(.basedOnSize)
            .id(s)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            HStack {
                if !single, s != .name {
                    Button("Назад") { go(Step(rawValue: s.rawValue - 1)) }.buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button(single ? "Готово" : isAnswered(s) ? "Дальше" : "Пропустить") { next(s) }
                    .buttonStyle(.ink)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    @ViewBuilder private func answer(_ s: Step) -> some View {
        switch s {
        case .name:
            field(loc("Имя"), $draft.name).onSubmit { next(s) }
            VStack(alignment: .leading, spacing: 10) {
                Text("Как о вас писать?").font(.subheadline).foregroundStyle(.secondary)
                FlowLayout(spacing: 8) {
                    ForEach(UserProfile.Form.allCases, id: \.self) { f in
                        chip(f.title, draft.form == f) { draft.form = draft.form == f ? nil : f }
                    }
                }
            }
        case .work:
            many(Self.occupations, $draft.occupations)
            field(loc("Например: дизайнер в банке"), $draft.work, lines: 1...3)
        case .people:
            people
        case .focus:
            field(loc("Например: запустить свой проект и больше спать"), $draft.focus, lines: 3...6)
        case .tone:
            FlowLayout(spacing: 8) {
                ForEach(UserProfile.Tone.allCases, id: \.self) { t in
                    chip(t.title, draft.tone == t) { draft.tone = draft.tone == t ? nil : t }
                }
            }
        }
    }

    private var people: some View {
        let taken = Set(draft.people.map { CorrectionBook.key($0.name) } + [CorrectionBook.key(draft.name)])
        let known = app.people.filter { !taken.contains(CorrectionBook.key($0)) }.prefix(8)
        return VStack(alignment: .leading, spacing: 12) {
            ForEach($draft.people) { $p in
                HStack(spacing: 8) {
                    field(loc("Имя"), $p.name).frame(maxWidth: 150)
                    field(loc("Кто это: жена, друг, коллега"), $p.role)
                    Button { withAnimation(Theme.motion) { draft.people.removeAll { $0.id == p.id } } } label: { Image(systemName: "xmark").font(.caption) }
                        .buttonStyle(RingButtonStyle(size: 30))
                        .accessibilityLabel("Убрать")
                }
            }
            Button("Добавить человека") { withAnimation(Theme.motion) { draft.people.append(.init()) } }.buttonStyle(.bordered)
            if !known.isEmpty {
                Text("Есть в ваших записях").font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                FlowLayout(spacing: 8) {
                    ForEach(known, id: \.self) { n in
                        chip(n, false) { withAnimation(Theme.motion) { draft.people.append(.init(name: n)) } }
                    }
                }
            }
        }
    }

    // MARK: Pieces

    private func field(_ prompt: String, _ text: Binding<String>, lines: ClosedRange<Int> = 1...1) -> some View {
        TextField(prompt, text: text, axis: lines.upperBound > 1 ? .vertical : .horizontal)
            .textFieldStyle(.plain)
            .lineLimit(lines)
            .font(.reading)
            .padding(12)
            .overlay { Theme.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke) }
    }

    private func many(_ all: [String], _ picked: Binding<[String]>) -> some View {
        FlowLayout(spacing: 8) {
            ForEach(all, id: \.self) { t in
                chip(Self.shown(t), picked.wrappedValue.contains(t)) {
                    if let i = picked.wrappedValue.firstIndex(of: t) { picked.wrappedValue.remove(at: i) } else { picked.wrappedValue.append(t) }
                }
            }
        }
    }

    private func chip(_ title: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(FacetButtonStyle(on: on))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Summary

    private var summary: some View {
        let ready = recordings.filter { $0.analysis != nil && $0.transcript != nil && processing.stage(for: $0.id) == nil }
        return VStack(alignment: .leading, spacing: 20) {
            Text(draft.tidy.isEmpty ? "Пока ничего не известно" : draft.name.isEmpty ? "Вот что я знаю" : "\(draft.name), вот что я знаю")
                .font(.title2.weight(.semibold))
            ScrollView {
                VStack(spacing: 0) {
                    ProfileFacts(profile: draft.tidy) { single = true; go($0) }
                    LearnedTaste()
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            VStack(alignment: .leading, spacing: 14) {
                Text(queued ? "Старые записи разбираются заново, это займёт время." : "Новые записи Murmeow разберёт с учётом этого.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button("Готово") { save(); dismiss() }.buttonStyle(.ink)
                    if !queued, !ready.isEmpty, !draft.tidy.isEmpty {
                        Button("Разобрать старые · \(ready.count)") {
                            save()
                            ready.forEach { processing.enqueue($0, .analyze) }
                            queued = true
                        }
                        .buttonStyle(.bordered)
                    }
                    Spacer(minLength: 0)
                    if !draft.tidy.isEmpty {
                        Button("Забыть") { forgetting = true }.buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .confirmationDialog("Забыть всё, что вы рассказали о себе?", isPresented: $forgetting) {
            Button("Забыть", role: .destructive) { draft = UserProfile(); save() }
        }
    }

    private func isAnswered(_ s: Step) -> Bool { !s.value(draft.tidy).isEmpty }

    // MARK: Moves

    private func next(_ s: Step) {
        save()
        if start != nil { dismiss() } else if single { single = false; go(nil) } else { go(Step(rawValue: s.rawValue + 1)) }
    }

    private func go(_ s: Step?) { withAnimation(Theme.motion) { step = s } }

    private func save() {
        guard draft.tidy != ProfileStore.shared.profile else { return }
        ProfileStore.shared.save(draft)
        PixelStage.shared.show(.smile)
        app.profileChanged()
    }
}

/// What the user told about themselves, a line for each question; tapping one asks it again.
struct ProfileFacts: View {
    var profile: UserProfile
    var ask: (ProfileView.Step) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let large = textSize.isAccessibilitySize
        let row = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        VStack(spacing: 0) {
            ForEach(ProfileView.Step.allCases, id: \.self) { s in
                let value = s.value(profile)
                Button { ask(s) } label: {
                    row {
                        Text(s.label).font(.subheadline).foregroundStyle(.secondary).frame(width: large ? nil : 84, alignment: .leading)
                        Text(value.isEmpty ? loc("Добавить") : value).foregroundStyle(value.isEmpty ? .tertiary : .primary)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Rectangle().fill(Theme.line).frame(height: 1)
            }
        }
    }
}

/// What was concluded from ratings and skipped questions: in plain words, and it can be taken back.
struct LearnedTaste: View {
    var body: some View {
        let lines = TasteStore.shared.lines
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Понял по вашим ответам").font(.subheadline).foregroundStyle(.secondary)
                ForEach(lines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                Button("Начать заново") { withAnimation(Theme.motion) { TasteStore.shared.startOver() } }
                    .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityHint("Murmeow забудет эти выводы, ответы останутся")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 16)
        }
    }
}

/// The top of the tab about the user: what they told, what was understood, and the ways to the settings.
struct AboutUser: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(spacing: 0) {
                ProfileFacts(profile: ProfileStore.shared.profile) { app.profileStep = $0; app.showProfile = true }
                LearnedTaste()
            }
            VStack(spacing: 0) {
                #if os(iOS)
                // On the Mac they have a tab.
                row("Настройки", "gearshape") { SettingsView() }
                #endif
                row("Внешний вид", "paintbrush.pointed") { StyleSettingsView() }
                row("Напоминания", "bell") { RemindersView() }
                row("Закрытые заметки", "lock") { VaultSettings() }
                row("Хранение", "externaldrive") { StorageView() }
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, @ViewBuilder _ page: @escaping () -> some View) -> some View {
        VStack(spacing: 0) {
            NavigationLink(destination: page) {
                HStack(spacing: 12) {
                    Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 24)
                    Text(title)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}

/// One quiet line on the main screen until it is answered or closed.
struct ProfileInvitation: View {
    /// An empty library has a big cat of its own.
    var cat = true
    @Environment(AppModel.self) private var app

    var body: some View {
        let store = ProfileStore.shared
        if store.profile.isEmpty, !store.declined {
            HStack(spacing: 12) {
                if cat { PixelCat().frame(width: 42) }
                Button { app.showProfile = true } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Расскажите о себе →").font(.headline)
                        Text("Пять коротких вопросов, чтобы Murmeow лучше вас понимал").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Button { withAnimation(Theme.motion) { store.decline() } } label: { Image(systemName: "xmark").font(.caption) }
                    .buttonStyle(RingButtonStyle(size: 30))
                    .accessibilityLabel("Не сейчас")
            }
            .padding(18)
            .overlay { Theme.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke) }
        }
    }
}
