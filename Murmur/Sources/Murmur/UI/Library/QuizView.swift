import SwiftData
import SwiftUI

/// Ten, twenty or thirty short questions about names from the user's own recordings, then a minute
/// of patience: the entity model learns from the answers right here, on the device.
struct QuizView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]

    private enum Item: Identifiable {
        case entity(EntityQuestion), graph(GraphQuestion)
        var id: String { switch self { case .entity(let q): q.id; case .graph(let q): q.id } }
    }

    private enum Phase { case loading, choose, asking, learning, done }

    @State private var phase = Phase.loading
    @State private var pool: [Item] = []
    @State private var items: [Item] = []
    @State private var at = 0
    @State private var choosing = false
    @State private var answered = 0
    @State private var added = 0
    @State private var before: EntityTrainer.Report?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Всё ли так?").eyebrow()
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").font(.caption) }
                    .buttonStyle(RingButtonStyle(size: 32))
                    .accessibilityLabel("Закрыть")
            }
            .padding(.bottom, 20)
            switch phase {
            case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .choose: choose
            case .asking: asking
            case .learning: learning
            case .done: done
            }
        }
        .padding(24)
        .frame(maxWidth: 560, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity)
        .background(Theme.paper)
        #if os(macOS)
        .frame(width: 520, height: 520)
        #endif
        .task { await load() }
        .interactiveDismissDisabled(phase == .learning)
    }

    // MARK: Steps

    private var choose: some View {
        VStack(alignment: .leading, spacing: 18) {
            if pool.isEmpty {
                Text("Пока не о чем спросить").font(.title2.weight(.semibold))
                Text("Запишите или импортируйте что-нибудь, где есть имена, места или компании.").foregroundStyle(.secondary)
            } else {
                Text("Сколько вопросов?").font(.title2.weight(.semibold))
                Text("Они про ваши записи. Из ответов Murmeow узнает, кто есть кто, и доучится прямо на устройстве.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    ForEach(sizes, id: \.self) { n in
                        Button("\(n)") { begin(n) }.buttonStyle(.bordered).accessibilityLabel("Вопросов: \(n)")
                    }
                }
                if pool.count < 30 { Text(loc("Сейчас есть \(pool.count) вопросов: записей пока мало.")).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    /// Never offers more than there is.
    private var sizes: [Int] {
        let fit = [10, 20, 30].filter { $0 <= pool.count }
        return pool.count < 30 && !fit.contains(pool.count) ? fit + [pool.count] : fit
    }

    @ViewBuilder private var asking: some View {
        if items.indices.contains(at) {
            let item = items[at]
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 3) {
                    ForEach(items.indices, id: \.self) { i in
                        Rectangle().fill(i <= at ? Theme.ink : Theme.line).frame(height: 5)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Вопрос \(at + 1) из \(items.count)")
                Group {
                    switch item {
                    case .entity(let q): entity(q)
                    case .graph(let q): graph(q)
                    }
                }
                .id(item.id)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                Spacer(minLength: 0)
                HStack {
                    Button("Не знаю") { skip(item) }.buttonStyle(.plain).foregroundStyle(.secondary)
                    Spacer()
                    if answered > 0 { Button("Закончить") { finish() }.buttonStyle(.plain).foregroundStyle(.secondary) }
                }
                .font(.subheadline)
            }
        }
    }

    private func entity(_ q: EntityQuestion) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            quote(sentence(q), EvidencePlace(id: q.recordingID, start: q.start, end: q.end))
            if choosing {
                Text("А что такое «\(q.heard)»?").font(.title2.weight(.semibold))
                FlowLayout(spacing: 8) {
                    ForEach(EntityModel.kinds.filter { $0 != q.kind }) { k in
                        Button(k.one.capitalizedFirst) { reply(q, .kind(k)) }.buttonStyle(.bordered)
                    }
                    Button("Просто слово") { reply(q, .nothing) }.buttonStyle(.bordered)
                    Button("Другое") { reply(q, .not) }.buttonStyle(.bordered)
                }
            } else {
                Text("«\(q.heard)» — это \(q.kind.one)?").font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Да") { reply(q, .kind(q.kind)) }.buttonStyle(.ink).keyboardShortcut(.return, modifiers: [])
                    Button("Нет") { withAnimation(Theme.motion) { choosing = true } }.buttonStyle(.bordered)
                }
            }
        }
    }

    private func graph(_ q: GraphQuestion) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if let e = q.evidence { quote(AttributedString("«\(PromiseFinder.tidy(e.quote))»"), EvidencePlace(id: e.recordingID, start: e.start, end: e.end)) }
            Text(q.text).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if q.kind == .who {
                    WhoField(question: q) { answered += 1; next() }
                } else {
                    Button("Да") { app.answer(q, .yes); answered += 1; next() }.buttonStyle(.ink).keyboardShortcut(.return, modifiers: [])
                    Button(q.kind == .done ? "Ещё нет" : "Нет") { app.answer(q, .no, correcting: false); answered += 1; next() }.buttonStyle(.bordered)
                }
            }
        }
    }

    private struct EvidencePlace { var id: UUID; var start: Double?; var end: Double? }

    private func quote(_ text: AttributedString, _ place: EvidencePlace) -> some View {
        HStack(alignment: .top, spacing: 12) {
            PlayQuote(evidence: Evidence(id: place.id, recordingID: place.id, quote: "", start: place.start, end: place.end, date: .now))
            Text(text).foregroundStyle(.secondary).lineLimit(6).padding(.top, 4)
        }
    }

    /// The word in question stands out in its sentence.
    private func sentence(_ q: EntityQuestion) -> AttributedString {
        var s = AttributedString(q.sentence)
        let ranges = EntityModel.words(q.sentence)
        if ranges.indices.contains(q.from), ranges.indices.contains(q.to),
           let a = AttributedString.Index(ranges[q.from].lowerBound, within: s), let b = AttributedString.Index(ranges[q.to].upperBound, within: s) {
            s[a..<b].foregroundColor = Theme.ink
            s[a..<b].font = .body.weight(.semibold)
            s[a..<b].underlineStyle = .single
        }
        return s
    }

    private var learning: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Учусь на ваших ответах").font(.title2.weight(.semibold))
            Text("Несколько секунд, прямо здесь.").foregroundStyle(.secondary)
            ProgressView().padding(.top, 8)
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 16) {
            let learner = EntityLearner.shared
            if learner.useful < 5 {
                Text("Записал").font(.title2.weight(.semibold))
                Text("Чтобы доучиться, нужно хотя бы пять ответов про слова, сейчас их \(learner.useful).").foregroundStyle(.secondary)
            } else if let r = learner.report {
                Text(r.kept ? "Модель доучилась" : "Оставил прежнюю модель").font(.title2.weight(.semibold))
                Text(r.kept ? "Ваши ответы уже применены к записям, а новые записи разберёт дообученная модель."
                     : "Новая версия вышла хуже прежней, поэтому её не взял. Сами ответы применены к записям.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ReportRows(report: r)
                if added > 0 { Text("Нашёл в старых записях ещё: \(added)").font(.subheadline) }
            }
            HStack(spacing: 10) {
                Button("Готово") { dismiss() }.buttonStyle(.ink)
                if !pool.isEmpty { Button("Ещё вопросы") { withAnimation(Theme.motion) { phase = .choose } }.buttonStyle(.bordered) }
            }
            .padding(.top, 6)
        }
    }

    // MARK: Moves

    private func load() async {
        guard phase == .loading else { return }
        await refill()
        phase = .choose
    }

    private func refill() async {
        var entity: [EntityQuestion] = []
        if let model = EntityModel.shared {
            let sources = recordings.prefix(200).compactMap { r in
                r.transcript.flatMap { t in AnalysisService.matchesLanguage(t.plainText, code: "ru") ? (id: r.id, transcript: t, entities: r.analysis?.entities ?? []) : nil }
            }
            let head = EntityLearner.shared.head ?? model.base, answered = EntityLearner.shared.answered
            entity = await Task.detached(priority: .userInitiated) { EntityQuestion.all(sources, model: model, head: head, answered: answered) }.value
        }
        let graph = app.moreQuestions.filter { $0.kind != .voice && ($0.kind != .done || Blocks.shared.tasks) }
        // Words teach the model, connections do not: three to one.
        var out: [Item] = [], g = graph.makeIterator()
        for (i, q) in entity.enumerated() {
            out.append(.entity(q))
            if i % 3 == 2, let x = g.next() { out.append(.graph(x)) }
        }
        while let x = g.next() { out.append(.graph(x)) }
        pool = out
    }

    private func begin(_ n: Int) {
        items = Array(pool.prefix(n))
        at = 0
        answered = 0
        withAnimation(Theme.motion) { phase = .asking }
    }

    private func reply(_ q: EntityQuestion, _ v: EntityAnswer.Verdict) {
        app.teach(q, v)
        answered += 1
        next()
    }

    private func skip(_ item: Item) {
        switch item {
        case .entity(let q): app.teach(q, .unsure)
        case .graph(let q): app.answer(q, .later)
        }
        next()
    }

    private func next() {
        withAnimation(Theme.motion) {
            choosing = false
            repeat { at += 1 } while at < items.count && stale(items[at])
        }
        if at >= items.count { finish() }
    }

    /// An earlier answer may have settled it: two names became one person.
    private func stale(_ item: Item) -> Bool {
        if case .graph(let q) = item { return !app.moreQuestions.contains { $0.id == q.id } }
        return false
    }

    private func finish() {
        withAnimation(Theme.motion) { phase = .learning }
        Task {
            added = await app.trainEntities()
            await refill()
            withAnimation(Theme.motion) { phase = .done }
        }
    }
}

struct ReportRows: View {
    var report: EntityTrainer.Report

    var body: some View {
        VStack(spacing: 0) {
            row(loc("Слова из ваших ответов"), report.before, report.taught)
            row(loc("Имена, которых не видела"), report.before, report.after)
            row(loc("Общие примеры"), report.baseBefore, report.baseAfter)
            Text("Сколько слов модель понимает верно: до обучения → после.\(report.answers < 20 ? " " + loc("Ответов пока мало, оценка грубая.") : "")")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
    }

    private func row(_ title: String, _ a: Double, _ b: Double) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(Int((a * 100).rounded())) → \(Int((b * 100).rounded())) %").monospacedDigit().fontWeight(.medium)
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// The small model in the settings.
struct EntityModelSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let learner = EntityLearner.shared
        Section {
            LabeledContent("Ответов про слова", value: "\(learner.useful)")
            LabeledContent("Модель", value: EntityModel.shared == nil ? loc("нет") : learner.head == nil ? loc("исходная") : loc("дообучена на вас"))
            if let r = learner.report { ReportRows(report: r) }
            if Blocks.shared.questions { Button("Ответить на вопросы") { app.showQuiz = true } }
            if learner.head != nil { Button("Вернуть исходную") { learner.reset() } }
        } header: {
            Text("Модель имён")
        } footer: {
            Text("Маленькая открытая модель rubert-tiny2, дообученная на разговорной речи. Находит людей, компании, места, продукты, события и даты. Учится на ваших ответах прямо на устройстве.")
        }
    }
}
