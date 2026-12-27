import SwiftData
import SwiftUI

/// Search and overview in one: numbers, calendar, people, tags and everything else found in
/// the recordings. Tapping any of them narrows the whole screen; several combine.
struct SearchView: View {
    @Binding var query: String
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    @State private var digests: [RecordingDigest] = []
    @State private var facets: [Facet] = []
    @State private var allResults = false
    @State private var opened: EntityRef?
    /// While on, tapping a name or tag corrects it instead of filtering.
    @State private var editing = false
    @Environment(AppModel.self) private var app
    @State private var scroll = ScrollPosition(edge: .top)

    /// Changes when anything the dashboard shows changes.
    private var signature: [Int] {
        recordings.map { r in
            var h = Hasher()
            h.combine(FollowUpStore.shared[r.id]?.facts); h.combine(app.openQuestion(about: r.id)); h.combine(r.replyToData?.count)
            h.combine(r.id); h.combine(r.title); h.combine(r.isFavorite)
            h.combine(r.analysisData); h.combine(r.transcriptData); h.combine(r.itemStateData)
            h.combine(r.speakerRaw); h.combine(r.promisesData); h.combine(r.analysisData?.count); h.combine(r.transcriptData?.count); h.combine(r.itemStateData?.count)
            return h.finalize()
        }
    }

    private var narrowed: Bool { !facets.isEmpty || !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Notes answer the words typed even while there are no recordings.
    private var hasNotes: Bool {
        #if os(iOS)
        facets.isEmpty && !FoundNotes.all(query).isEmpty
        #else
        false
        #endif
    }

    var body: some View {
        let index = LibraryIndex(digests, query: query, facets: facets)
        let style = StyleStore.shared
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    #if os(iOS)
                    if facets.isEmpty { FoundNotes(query: query) }
                    #endif
                    if recordings.isEmpty, hasNotes {
                        EmptyView()
                    } else if recordings.isEmpty {
                        CatNotice("Пока пусто",
                                               description: Text("Здесь появятся люди, метки и даты из ваших записей"))
                            .padding(.top, 60)
                    } else {
                        AskInvitation(query: query)
                        quick(index)
                        if !facets.isEmpty { activeFacets }
                        if narrowed { results(index) }
                        if !index.recordings.isEmpty {
                            numbers(index)
                        }
                        if !narrowed, Blocks.shared.tasks, !style.isHidden(.openItems) { OpenItemsSection(recordings: recordings) }
                        if !narrowed { FollowUpInvitation(); QuestionCard() }
                        if !style.isHidden(.entities) {
                            if !narrowed { SoonSection(days: app.board.days) }
                            EntityBoardSection(things: things(index), narrowed: narrowed, open: { opened = $0 }) { t in toggle(t.kind == .person ? .person(t.name) : .entity(t.kind, t.name)) }
                        }
                        // Stays while a day is picked, so another one can be chosen.
                        ActivityCalendar(days: calendarDays, selected: selectedDay) { day in pick(day: day) }
                        if !style.isHidden(.entities), !narrowed { GraphSection() }
                        if !style.isHidden(.tags) { chips(loc("Метки"), index.tags) }
                        if !style.isHidden(.metrics) { chips(loc("Эмоции"), index.emotions) }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .padding(.bottom, 40)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
                .animation(Theme.motion, value: facets)
            }
            .scrollPosition($scroll)
            // Filters are picked far below the results they produce.
            .onChange(of: facets) { old, new in
                if new.count >= old.count { withAnimation(Theme.motion) { scroll.scrollTo(edge: .top) } }
            }
            .background { AuroraBackground() }
            .navigationTitle("Поиск")
            .searchable(text: $query, prompt: "Слова, люди, метки…")
            #if os(iOS)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { ProfileButton() } }
            .navigationDestination(for: NoteRef.self) { NoteView(ref: $0) }
            #endif
            .navigationDestination(for: PersonRef.self) { PersonView(ref: $0) }
            .navigationDestination(item: $opened) { EntityPage(ref: $0) }
            .navigationDestination(for: UUID.self) { id in
                if let rec = recordings.first(where: { $0.id == id }) {
                    RecordingDetailView(recording: rec)
                } else {
                    CatNotice("Запись удалена")
                }
            }
        }
        .onChange(of: signature, initial: true) {
            let titles = Dictionary(recordings.map { ($0.id, $0.shownTitle) }, uniquingKeysWith: { a, _ in a })
            digests = recordings.map {
                RecordingDigest(id: $0.id, title: $0.title, createdAt: $0.createdAt, duration: $0.duration,
                                transcript: $0.transcript, analysis: $0.analysis, states: $0.itemStates,
                                speaker: $0.speaker?.name, promises: $0.openPromises, favorite: $0.isFavorite,
                                added: FollowUpStore.shared[$0.id]?.facts ?? [], parent: $0.replyTo.flatMap { titles[$0.recordingID] },
                                asked: app.openQuestion(about: $0.id).map { QuestionTranslations.shared.shown($0.text) })
            }
            dropStaleFacets()
        }
        #if DEBUG && os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .openName)) { opened = $0.object as? EntityRef }
        #endif
        .onChange(of: query) { allResults = false }
        .onChange(of: Blocks.shared.tasks) { _, on in if !on { facets.removeAll { $0 == .mark(.tasks) } } }
    }

    // MARK: Filters

    private func toggle(_ f: Facet) {
        if editing, let t = target(f) { app.correcting = t; return }
        allResults = false
        if let i = facets.firstIndex(of: f) { facets.remove(at: i) } else { facets.append(f) }
    }

    private func target(_ f: Facet) -> CorrectionTarget? {
        switch f {
        case .person(let s):
            let role = digests.lazy.flatMap(\.people).first { LibraryIndex.key(.person($0.name)) == LibraryIndex.key(f) && !$0.role.isEmpty }?.role
            return .init(field: .entity, name: s, kind: .person, detail: role ?? "")
        case .entity(let kind, let s): return .init(field: .entity, name: s, kind: kind, detail: "")
        case .tag(let s): return .init(field: .tag, name: s)
        case .emotion(let s): return .init(field: .emotion, name: s)
        case .day, .mark: return nil
        }
    }

    /// A renamed or deleted name can't stay a filter: nothing would match it.
    private func dropStaleFacets() {
        facets.removeAll { f in
            if case .day = f { return false }
            let key = LibraryIndex.key(f)
            return !digests.contains { $0.facets.contains(key) }
        }
    }

    private var selectedDay: Date? {
        for case .day(let d) in facets { return d }
        return nil
    }

    /// Only one day at a time: a recording can't be made on two.
    private func pick(day: Date) {
        let same = selectedDay == day
        facets.removeAll { if case .day = $0 { true } else { false } }
        allResults = false
        if !same { facets.append(.day(day)) }
    }

    /// Days under every filter except the picked day itself.
    private var calendarDays: [Date: Int] {
        LibraryIndex(digests, query: query, facets: facets.filter { if case .day = $0 { false } else { true } }).days
    }

    /// The ways to cut the library that need no name: starred, important, made today.
    @ViewBuilder
    private func quick(_ index: LibraryIndex) -> some View {
        let today = LibraryIndex.calendar.startOfDay(for: .now)
        let marks = Facet.Mark.allCases.filter { $0 != .tasks || Blocks.shared.tasks }.map { m in
            (m, index.recordings.count { $0.facets.contains(LibraryIndex.key(.mark(m))) })
        }.filter { m, n in n > 0 && !facets.contains(.mark(m)) }
        let new = selectedDay == nil ? index.days[today] ?? 0 : 0
        if !marks.isEmpty || new > 0 {
            FlowLayout(spacing: 8) {
                if new > 0 { quickChip(loc("Сегодня"), new) { pick(day: today) } }
                ForEach(marks, id: \.0) { m, n in quickChip(m.title, n) { toggle(.mark(m)) } }
            }
        }
    }

    private func quickChip(_ title: String, _ count: Int, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .buttonStyle(FacetButtonStyle(on: false))
    }

    private var activeFacets: some View {
        FlowLayout(spacing: 8) {
            ForEach(facets) { f in
                Button { toggle(f) } label: {
                    HStack(spacing: 6) {
                        Text(f.label).lineLimit(1)
                        Image(systemName: "xmark").font(.caption2)
                    }
                }
                .buttonStyle(FacetButtonStyle(on: true))
                .accessibilityLabel("Убрать фильтр \(f.label)")
            }
            if facets.count > 1 {
                Button("Сбросить") { facets = [] }.buttonStyle(FacetButtonStyle(on: false))
            }
        }
    }

    /// Names from what is left after the filters; the ones that were typed come first.
    private func things(_ index: LibraryIndex) -> [EntityBoard.Thing] {
        guard narrowed else { return app.board.things }
        let left = Set(index.recordings.map(\.id)), words = LibraryIndex.words(query)
        let all = app.board.things.filter { t in t.recordings.contains(where: left.contains) }
        func typed(_ t: EntityBoard.Thing) -> Bool { !words.isEmpty && words.allSatisfy(LibraryIndex.fold(t.name).contains) }
        return all.filter(typed) + all.filter { !typed($0) }
    }

    // MARK: Results

    private func results(_ index: LibraryIndex) -> some View {
        let words = LibraryIndex.words(query)
        let shown = allResults ? index.recordings : Array(index.recordings.prefix(5))
        return VStack(alignment: .leading, spacing: 0) {
            DashboardTitle(title: loc("Записи"), count: index.recordings.count)
            if index.recordings.isEmpty {
                Text("Ничего не нашлось").font(.subheadline).foregroundStyle(.secondary).padding(.top, 14)
            }
            ForEach(shown) { r in
                NavigationLink(value: r.id) {
                    VStack(alignment: .leading, spacing: 5) {
                        RecordingMeta(date: r.createdAt, duration: r.duration > 0 ? r.duration : nil, tasks: r.openItems,
                                      importance: r.importance, mood: r.sentiment)
                        Text(r.title).font(.headline).lineLimit(2)
                        if let parent = r.parent {
                            Label("К записи «\(parent)»", systemImage: "arrow.triangle.branch").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                        let snippet = r.snippet(words)
                        if !snippet.isEmpty { Text(snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                        if let asked = r.asked {
                            Label(asked, systemImage: "questionmark.bubble").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.vertical, 14)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(RowButtonStyle())
                Rectangle().fill(Theme.line).frame(height: 1)
            }
            if index.recordings.count > 5 {
                MoreButton(expanded: $allResults, total: index.recordings.count).padding(.top, 12)
            }
        }
    }

    // MARK: Numbers

    /// "12 записей" without its number, which stands above.
    private static func word(_ s: String) -> String { String(s.drop { !$0.isLetter }) }

    private func numbers(_ index: LibraryIndex) -> some View {
        let style = StyleStore.shared
        var cells = [("count", "\(index.recordings.count)", Self.word(loc("\(index.recordings.count) записей"))),
                     ("time", TimeFormat.human(index.duration), loc("звука"))]
        if Blocks.shared.tasks, !style.isHidden(.tasks) {
            cells.append(("open", "\(index.openItems)", Self.word(loc("\(index.openItems) открытых дел"))))
        }
        if !style.isHidden(.metrics), let s = index.sentiment { cells.append(("tone", Theme.sentimentLabel(s), loc("тональность в среднем"))) }
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 20), GridItem(.flexible())], alignment: .leading, spacing: 18) {
            ForEach(cells, id: \.0) { _, value, label in
                VStack(alignment: .leading, spacing: 3) {
                    Text(value)
                        .font(.title2.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .contentTransition(.opacity)
                    Text(label).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private func chips(_ title: String, _ items: [LibraryIndex.Count]) -> some View {
        if !items.isEmpty { FacetChips(title: title, items: items, isOn: facets.contains, toggle: toggle, editing: $editing) }
    }
}

// MARK: - Parts

private struct DashboardTitle: View {
    var title: String
    var count: Int?
    var editing: Binding<Bool>?

    var body: some View {
        HStack(spacing: 8) {
            Text(title).eyebrow()
            if let count { Text("\(count)").eyebrow().foregroundStyle(.tertiary) }
            Rectangle().fill(Theme.line).frame(height: 1)
            if let editing {
                Button { withAnimation(Theme.motion) { editing.wrappedValue.toggle() } } label: {
                    Image(systemName: editing.wrappedValue ? "checkmark" : "pencil")
                        .font(.subheadline)
                        .frame(width: 32, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(editing.wrappedValue ? AnyShapeStyle(Theme.ink) : AnyShapeStyle(.secondary))
                .accessibilityLabel(editing.wrappedValue ? "Закончить правку" : "Править: \(title)")
            }
        }
    }
}

private struct MoreButton: View {
    @Binding var expanded: Bool
    var total: Int

    var body: some View {
        Button(expanded ? "Свернуть" : "Показать все \(total)") { withAnimation(Theme.motion) { expanded.toggle() } }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

/// The system's button with a capsule; prominent while it filters.
struct FacetButtonStyle: PrimitiveButtonStyle {
    var on: Bool

    func makeBody(configuration: Configuration) -> some View {
        let button = Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.font(.subheadline).lineLimit(1).frame(maxWidth: 300).fixedSize()
        }
        if on { button.buttonStyle(.ink).buttonBorderShape(.capsule) } else { button.buttonStyle(.bordered).buttonBorderShape(.capsule) }
    }
}

private struct FacetChips: View {
    var title: String
    var items: [LibraryIndex.Count]
    var isOn: (Facet) -> Bool
    var toggle: (Facet) -> Void
    @Binding var editing: Bool
    @State private var expanded = false
    private let limit = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DashboardTitle(title: title, count: items.count, editing: $editing)
            FlowLayout(spacing: 8) {
                ForEach(expanded ? items : Array(items.prefix(limit))) { c in
                    let on = isOn(c.facet)
                    Button { toggle(c.facet) } label: {
                        HStack(spacing: 6) {
                            Text(c.facet.label.count > 32 ? c.facet.label.prefix(31) + "…" : c.facet.label).lineLimit(1)
                            if editing {
                                Image(systemName: "pencil").font(.caption2).opacity(0.55)
                            } else if c.count > 1 {
                                Text("\(c.count)").monospacedDigit().opacity(0.55)
                            }
                        }
                    }
                    .buttonStyle(FacetButtonStyle(on: on))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            if items.count > limit { MoreButton(expanded: $expanded, total: items.count) }
        }
    }
}

/// Month grid: days with recordings are filled, darker the more there are.
private struct ActivityCalendar: View {
    var days: [Date: Int]
    var selected: Date?
    var pick: (Date) -> Void
    @State private var month: Date?

    private var calendar: Calendar { LibraryIndex.calendar }
    private func start(of d: Date) -> Date { calendar.dateInterval(of: .month, for: d)!.start }

    var body: some View {
        // Opens on the latest month that has something in it.
        let shown = month ?? start(of: days.keys.max() ?? .now)
        let last = max(start(of: days.keys.max() ?? .now), start(of: .now))
        let first = start(of: days.keys.min() ?? .now)
        VStack(alignment: .leading, spacing: 12) {
            DashboardTitle(title: loc("Даты"))
            HStack {
                Text(shown.formatted(.dateTime.month(.wide).year().locale(LibraryIndex.locale)).capitalizedFirst)
                    .font(.headline)
                    .contentTransition(.opacity)
                Spacer()
                step("chevron.left", loc("Предыдущий месяц"), by: -1, from: shown).disabled(shown <= first)
                step("chevron.right", loc("Следующий месяц"), by: 1, from: shown).disabled(shown >= last)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(weekdays, id: \.self) {
                    Text($0).font(.caption2).foregroundStyle(.tertiary)
                }
                ForEach(cells(shown), id: \.slot) { cell in
                    if let day = cell.day { dayCell(day) } else { Color.clear.frame(height: 36) }
                }
            }
        }
        // Filters can leave the shown month outside the range; start over from the latest.
        .onChange(of: days) { if selected == nil { month = nil } }
    }

    /// "Пн", "Вт"… from the first day of the week.
    private var weekdays: [String] {
        let names = calendar.shortStandaloneWeekdaySymbols, first = calendar.firstWeekday - 1
        return (names[first...] + names[..<first]).map(\.capitalizedFirst)
    }

    private struct Cell: Hashable { var slot: Int; var day: Date? }

    private func cells(_ month: Date) -> [Cell] {
        let lead = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: month)!.count
        return (0..<lead).map { Cell(slot: $0, day: nil) }
            + (0..<count).map { Cell(slot: lead + $0, day: calendar.date(byAdding: .day, value: $0, to: month)) }
    }

    private func dayCell(_ day: Date) -> some View {
        let n = days[day] ?? 0
        let on = selected == day
        return Button { pick(day) } label: {
            Text("\(calendar.component(.day, from: day))")
                .font(.subheadline.weight(n > 0 ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(on ? AnyShapeStyle(Theme.paper) : n > 0 ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(on ? Theme.ink : n > 0 ? Theme.ink.opacity(min(0.10 + 0.08 * Double(n - 1), 0.34)) : .clear, in: .rect(cornerRadius: 9))
                .overlay {
                    if calendar.isDateInToday(day) { Theme.card.strokeBorder(Color.primary.opacity(0.4), lineWidth: Theme.stroke) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(n == 0 && !on)
        .accessibilityLabel("\(day.formatted(.dateTime.day().month(.wide).locale(LibraryIndex.locale))), записей: \(n)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func step(_ symbol: String, _ label: String, by n: Int, from shown: Date) -> some View {
        Button {
            withAnimation(Theme.motion) { month = calendar.date(byAdding: .month, value: n, to: shown) }
        } label: { Image(systemName: symbol).font(.caption) }
            .buttonStyle(RingButtonStyle(size: 32))
            .accessibilityLabel(label)
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
