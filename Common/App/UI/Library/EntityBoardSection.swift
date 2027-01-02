import SwiftUI

/// "Скоро": the days ahead, in the words they were spoken of.
struct SoonSection: View {
    var days: [EntityBoard.Day]
    @State private var all = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // Large text needs the whole width: the day goes above the words.
        let large = textSize.isAccessibilitySize
        let row = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
        if !days.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: loc("Скоро"), symbol: "").padding(.bottom, 4)
                ForEach(all ? days : Array(days.prefix(4))) { d in
                    NavigationLink { RecordingPage(id: d.quote.recording) } label: {
                        row {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(day(d.day)).font(.subheadline.weight(.semibold))
                                Text(d.day.formatted(.dateTime.day().month(.abbreviated).locale(LibraryIndex.locale))).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(width: large ? nil : 82, alignment: .leading)
                            Text(d.quote.text).font(.reading).lineSpacing(2).lineLimit(large ? 6 : 3)
                        }
                        .multilineTextAlignment(.leading)
                        .padding(.vertical, 11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(RowButtonStyle())
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
                if days.count > 4 {
                    Button(all ? "Свернуть" : "Ещё \(days.count - 4)") { withAnimation(Theme.motion) { all.toggle() } }
                        .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary).padding(.top, 12)
                }
            }
        }
    }

    private func day(_ d: Date) -> String {
        switch DueDate.days(d) {
        case 0: loc("Сегодня")
        case 1: loc("Завтра")
        case 2...6: d.formatted(.dateTime.weekday(.wide).locale(LibraryIndex.locale)).capitalizedFirst
        default: DueDate.days(d) < 14 ? loc("Через неделю") : DueDate.days(d) < 60 ? loc("Через \(DueDate.days(d) / 7) нед.") : loc("Через \((DueDate.days(d) + 15) / 30) мес.")
        }
    }
}

/// "Кто и что": everything named in the recordings as one list. Tap opens the page, swipe right
/// keeps it on top, left puts it away; the icon says what it is and changes it.
struct EntityBoardSection: View {
    var things: [EntityBoard.Thing]
    /// A filter or a search is on: nothing is tucked away then.
    var narrowed: Bool
    var open: (EntityRef) -> Void
    var filter: (EntityBoard.Thing) -> Void
    @Environment(AppModel.self) private var app
    @State private var kind: RecordingAnalysis.EntityKind?
    @State private var expanded = false
    @State private var minor = false
    @State private var hidden = false
    @State private var sorting = UserDefaults.standard.bool(forKey: "MurmurSorting")
    @State private var picked: [String] = []
    private let limit = 8

    private var marks: EntityMarks { .shared }

    var body: some View {
        let seen = things.filter { marks[$0.id] != .hidden }, away = things.filter { marks[$0.id] == .hidden }
        // The last one of its kind may have just been moved elsewhere.
        let kinds = RecordingAnalysis.EntityKind.allCases.filter { k in seen.contains { $0.kind == k } }
        let kind = kind.flatMap { kinds.contains($0) ? $0 : nil }
        let mine = seen.filter { kind == nil || $0.kind == kind }
        let ordered = mine.filter { marks[$0.id] == .pinned } + mine.filter { marks[$0.id] != .pinned }
        let main = ordered.filter { narrowed || !$0.minor || marks[$0.id] == .pinned }, rest = ordered.filter { t in !main.contains { $0.id == t.id } }
        if !things.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text("Кто и что").eyebrow()
                    Rectangle().fill(Theme.line).frame(height: 1)
                    Button(sorting ? "Готово" : "Разобрать") { withAnimation(Theme.motion) { sorting.toggle(); picked = [] } }
                        .buttonStyle(.plain).font(.subheadline).foregroundStyle(sorting ? .primary : .secondary)
                        .frame(minHeight: 32)
                }
                if kinds.count > 1 { tabs(kinds, kind, seen).padding(.vertical, 8) }
                if sorting { tray }
                rows(expanded || sorting || narrowed && main.count <= 12 ? main : Array(main.prefix(limit)))
                HStack(spacing: 18) {
                    if main.count > limit, !sorting, !(narrowed && main.count <= 12) { more(expanded ? loc("Свернуть") : loc("Ещё \(main.count - limit)"), $expanded) }
                    if !rest.isEmpty { more(minor ? loc("Скрыть редкие") : loc("Редкие \(rest.count)"), $minor) }
                    if !away.isEmpty { more(hidden ? loc("Убрать скрытые") : loc("Скрытые \(away.count)"), $hidden) }
                }
                .padding(.top, 12)
                if minor, !rest.isEmpty { rows(rest) }
                if hidden { rows(away) }
            }
        }
    }

    private func more(_ title: String, _ on: Binding<Bool>) -> some View {
        Button(title) { withAnimation(Theme.motion) { on.wrappedValue.toggle() } }
            .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 32)
    }

    private func tabs(_ kinds: [RecordingAnalysis.EntityKind], _ kind: RecordingAnalysis.EntityKind?, _ seen: [EntityBoard.Thing]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                tab(loc("Все"), seen.count, on: kind == nil) { self.kind = nil }
                ForEach(kinds) { k in tab(k.short, seen.count { $0.kind == k }, on: kind == k) { self.kind = k } }
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private func tab(_ title: String, _ n: Int, on: Bool, _ pick: @escaping () -> Void) -> some View {
        Button { withAnimation(Theme.motion) { pick(); expanded = false } } label: {
            HStack(spacing: 6) { Text(title); Text("\(n)").monospacedDigit().opacity(0.55) }
        }
        .buttonStyle(FacetButtonStyle(on: on))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Sorting many at once

    private var tray: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(picked.isEmpty ? "Отметьте, что лежит не там" : "Отмечено \(picked.count). Куда переложить?").font(.subheadline).foregroundStyle(.secondary)
            FlowLayout(spacing: 8) {
                ForEach(RecordingAnalysis.EntityKind.allCases.filter { $0 != .date }) { k in
                    action(k.short, k.symbol) { app.sort(names, as: k) }
                }
                if picked.count > 1 { action(loc("Это одно и то же"), "arrow.triangle.merge") { app.merge(names) } }
                action(loc("Скрыть"), "eye.slash") { names.forEach { marks[$0] = .hidden } }
            }
            .disabled(picked.isEmpty)
            .opacity(picked.isEmpty ? 0.4 : 1)
        }
        .padding(.vertical, 10)
    }

    /// In the order of the list: the first is the one spoken of most.
    private var names: [String] { things.filter { picked.contains($0.id) }.map(\.name) }

    private func action(_ title: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button { withAnimation(Theme.motion) { act(); picked = [] } } label: { Label(title, systemImage: symbol) }.buttonStyle(FacetButtonStyle(on: false))
    }

    // MARK: Rows

    private func rows(_ list: [EntityBoard.Thing]) -> some View {
        ForEach(list) { t in
            row(t)
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }

    @ViewBuilder
    private func row(_ t: EntityBoard.Thing) -> some View {
        let mark = marks[t.id]
        if sorting {
            let on = picked.contains(t.id)
            Button { if on { picked.removeAll { $0 == t.id } } else { picked.append(t.id) } } label: {
                HStack(spacing: 14) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? .primary : .tertiary).frame(width: 34)
                    text(t, mark)
                }
                .padding(.vertical, 10)
                .contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityAddTraits(on ? .isSelected : [])
        } else {
            SwipeToRate(rating: nil, yes: mark == .pinned ? (loc("Открепить"), "pin.slash") : (loc("Важное"), "pin"), no: mark == .hidden ? (loc("Вернуть"), "eye") : (loc("Скрыть"), "eye.slash"), rate: { v in
                withAnimation(Theme.motion) { v > 0 ? pin(t) : hide(t) }
            }) {
                HStack(spacing: 14) {
                    Menu { menu(t) } label: { EntityIcon(name: t.name, kind: t.kind) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .accessibilityLabel("Что это: \(t.kind.one)")
                    // A tap, not a link: a link would also open when a swipe ends on it.
                    text(t, mark)
                        .contentShape(.rect)
                        .onTapGesture { open(EntityRef(kind: t.kind, name: t.name)) }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { open(EntityRef(kind: t.kind, name: t.name)) }
                }
                .padding(.vertical, 10)
            }
            .contextMenu { menu(t) }
        }
    }

    private func text(_ t: EntityBoard.Thing, _ mark: EntityMarks.Mark?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(t.name).font(.body.weight(.medium)).lineLimit(1)
                if mark == .pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Важное") }
                Spacer(minLength: 8)
                Text((t.recordings.count > 1 ? "\(t.recordings.count) · " : "") + RelativeAge.short(t.last)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            }
            if let q = t.quote?.text ?? (t.detail.isEmpty ? nil : t.detail) { Text(q).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func menu(_ t: EntityBoard.Thing) -> some View {
        Section("Это") {
            ForEach(RecordingAnalysis.EntityKind.allCases.filter { $0 != .date }) { k in
                Button { app.sort([t.name], as: k) } label: { Label(k.one.capitalizedFirst, systemImage: k == t.kind ? "checkmark" : k.symbol) }.disabled(k == t.kind)
            }
        }
        Section {
            Button { filter(t) } label: { Label("Показать записи", systemImage: "line.3.horizontal.decrease") }
            Button { app.correcting = .init(field: .entity, name: t.name, kind: t.kind, detail: t.detail) } label: { Label("Исправить или объединить", systemImage: "pencil") }
            Button { pin(t) } label: { Label(marks[t.id] == .pinned ? "Открепить" : "Важное", systemImage: "pin") }
            Button { hide(t) } label: { Label(marks[t.id] == .hidden ? "Вернуть" : "Скрыть", systemImage: marks[t.id] == .hidden ? "eye" : "eye.slash") }
        }
    }

    private func pin(_ t: EntityBoard.Thing) { marks[t.id] = marks[t.id] == .pinned ? nil : .pinned }
    private func hide(_ t: EntityBoard.Thing) { marks[t.id] = marks[t.id] == .hidden ? nil : .hidden }
}

/// The first letter for people, a sign of the kind for the rest.
struct EntityIcon: View {
    var name: String
    var kind: RecordingAnalysis.EntityKind

    var body: some View {
        Group {
            if kind == .person { Text(name.prefix(1).uppercased()).font(.subheadline.weight(.semibold)) } else { Image(systemName: kind.symbol).font(.subheadline) }
        }
        .foregroundStyle(Theme.ink)
        .frame(width: 34, height: 34)
        .overlay(Circle().strokeBorder(Theme.outline, lineWidth: Theme.stroke))
        .contentShape(.circle)
    }
}

/// On the page of a name: the days ahead, what it goes together with, and its second self.
struct EntityAround: View {
    var name: String
    /// Shown elsewhere on the page already.
    var except: Set<String> = []
    @Environment(AppModel.self) private var app

    var body: some View {
        let twins = app.board.twins(of: name)
        let near = app.board.near(name).filter { t in EntityMarks.shared[t.id] != .hidden && !except.contains(t.id) && !twins.contains { $0.id == t.id } }
        ForEach(twins) { t in
            VStack(alignment: .leading, spacing: 10) {
                Text("Есть ещё «\(t.name)». Это одно и то же?").font(.subheadline).foregroundStyle(.secondary)
                // The fuller name stays.
                Button("Объединить") { withAnimation(Theme.motion) { app.merge(t.name.count > name.count ? [t.name, name] : [name, t.name]) } }.buttonStyle(.bordered)
            }
        }
        SoonSection(days: app.board.days(of: name))
        if !near.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: loc("Рядом упоминали"), symbol: "")
                FlowLayout(spacing: 8) {
                    ForEach(near.prefix(12)) { t in
                        NavigationLink { EntityPage(ref: EntityRef(kind: t.kind, name: t.name)) } label: { Label(t.name, systemImage: t.kind.symbol) }
                            .buttonStyle(FacetButtonStyle(on: false))
                    }
                }
            }
        }
    }
}

/// Keeps a name at the top of "Кто и что".
struct PinButton: View {
    var name: String

    var body: some View {
        let on = EntityMarks.shared[name] == .pinned
        Button { withAnimation(Theme.motion) { EntityMarks.shared[name] = on ? nil : .pinned } } label: {
            Image(systemName: on ? "pin.fill" : "pin").frame(width: 34, height: 34).contentShape(.rect).contentTransition(.symbolEffect(.replace))
        }
        .foregroundStyle(on ? .primary : .secondary)
        .accessibilityLabel(on ? "Открепить" : "Закрепить как важное")
    }
}

extension RecordingAnalysis.EntityKind {
    var short: String {
        switch self {
        case .product: loc("Продукты")
        case .date: loc("Даты")
        default: title
        }
    }
}
