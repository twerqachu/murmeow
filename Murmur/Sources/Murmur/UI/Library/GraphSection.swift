import SwiftData
import SwiftUI

/// Watches the library and keeps the graph up to date. Draws nothing.
struct GraphKeeper: View {
    @Environment(AppModel.self) private var app
    @Query private var recordings: [Recording]

    var body: some View {
        Color.clear.onChange(of: recordings.map(\.graphKey), initial: true) {
            app.rebuildGraph(recordings)
            app.rebuildBoard(recordings)
            app.reminders.sync()
            app.refreshWidgets()
        }
    }
}

/// Plays the seconds something was said in.
struct PlayQuote: View {
    var evidence: Evidence
    @Environment(AppModel.self) private var app
    @Environment(AudioPlayer.self) private var player

    var body: some View {
        if let start = evidence.start, let rec = app.recording(evidence.recordingID), rec.hasAudio {
            let on = player.clipID == evidence.id
            Button {
                if on { player.pause() } else { player.playClip(rec.audioURL, id: evidence.id, from: start, to: evidence.end ?? start + 8) }
            } label: {
                Image(systemName: on ? "stop.fill" : "play.fill")
                    .font(.system(size: 10))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 30, height: 30)
                    .overlay(PixelRect.round.strokeBorder(on ? Theme.ink : Theme.outline, lineWidth: Theme.stroke))
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(on ? "Остановить" : "Послушать")
        }
    }
}

/// "Всё ли так?": one question at a time about what was worked out from the recordings.
struct QuestionCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if Blocks.shared.questions, let q = app.questions.first {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Всё ли так?").eyebrow()
                    Spacer()
                    if app.questions.count > 1 { Text("ещё \(app.questions.count - 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
                Text(q.text).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if let e = q.evidence {
                    HStack(spacing: 12) {
                        PlayQuote(evidence: e)
                        Text("«\(PromiseFinder.tidy(e.quote))»").font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                HStack(spacing: 10) {
                    if q.kind == .voice {
                        Button("Указать") { app.askingSpeaker = q.recordingID.flatMap(app.recording) }.buttonStyle(.ink)
                    } else if q.kind == .who {
                        WhoField(question: q)
                    } else {
                        Button("Да") { app.answer(q, .yes) }.buttonStyle(.ink)
                        Button(q.kind == .done ? "Ещё нет" : "Нет") { app.answer(q, .no) }.buttonStyle(.line)
                    }
                    Spacer()
                    Button("Позже") { app.answer(q, .later) }.buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(18)
            .overlay { PixelRect.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke) }
            .id(q.id)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
        }
    }
}

/// "Кто это для вас?" has no yes or no: a word is typed, or it doesn't matter.
struct WhoField: View {
    @Environment(AppModel.self) private var app
    var question: GraphQuestion
    var done: () -> Void = {}
    @State private var role = ""

    var body: some View {
        TextField("Друг, коллега, сосед", text: $role)
            .textFieldStyle(.plain)
            .submitLabel(.done)
            .onSubmit(save)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .overlay { PixelRect.pill.strokeBorder(Theme.outline, lineWidth: Theme.stroke) }
        if role.trimmingCharacters(in: .whitespaces).isEmpty {
            Button("Неважно") { app.answer(question, .no); done() }.buttonStyle(.line)
        } else {
            Button("Готово", action: save).buttonStyle(.ink)
        }
    }

    private func save() {
        guard !role.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        app.answerWho(question, role)
        done()
    }
}

/// The picture of connections with the user in the middle. Tap someone to see what they rest on.
struct GraphSection: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var selected: String?
    @State private var layouts = Layouts()

    /// Positions are worked out once per graph, not on every tap.
    private final class Layouts {
        private var key = 0
        private var at: [String: CGPoint] = [:]
        func layout(_ nodes: [PeopleGraph.Node], _ links: [PeopleGraph.Link], aspect: Double) -> [String: CGPoint] {
            var h = Hasher()
            h.combine(nodes.map(\.id)); h.combine(links.map(\.id)); h.combine(aspect)
            let k = h.finalize()
            if k != key { (key, at) = (k, PeopleGraph.layout(nodes, links, aspect: aspect)) }
            return at
        }
    }

    var body: some View {
        let core = app.graph.core()
        if !core.nodes.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: loc("Связи"), symbol: "")
                GeometryReader { g in picture(core.nodes, core.links, g.size) }
                    .frame(height: core.nodes.count < 5 ? 260 : 360)
                if let id = selected, let n = app.graph.node(id) { details(n) } else {
                    Text(loc("Нажмите на человека. Пунктир — догадка") + (Blocks.shared.tasks ? loc(", квадратики бегут от того, кто обещал.") : "."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .animation(Theme.motion, value: selected)
            if Blocks.shared.questions { Button { app.showQuiz = true } label: {
                HStack {
                    Text("Проверить 10, 20 или 30 подряд").font(.subheadline)
                    Spacer()
                    Text("→")
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.vertical, 6) }
        }
    }

    private func picture(_ nodes: [PeopleGraph.Node], _ links: [PeopleGraph.Link], _ size: CGSize) -> some View {
        let area = CGRect(x: 40, y: 26, width: max(1, size.width - 80), height: max(1, size.height - 72))
        let at = layouts.layout(nodes, links, aspect: area.width / area.height)
            .mapValues { CGPoint(x: area.minX + $0.x * area.width, y: area.minY + $0.y * area.height) }
        let owing = Blocks.shared.tasks && links.contains { $0.owes + $0.owed > 0 }
        return ZStack {
            TimelineView(.animation(minimumInterval: 1 / 20, paused: still || !owing)) { t in
                Canvas { ctx, _ in
                    for l in links {
                        guard let a = at[l.a], let b = at[l.b] else { continue }
                        let near = selected == nil || l.a == selected || l.b == selected
                        var line = Path()
                        line.move(to: a)
                        line.addLine(to: b)
                        // Between two others it is a guess until the user agrees.
                        let guess = l.a != PeopleGraph.me && l.b != PeopleGraph.me && !l.confirmed && l.talks == 0
                        ctx.stroke(line, with: .color(.primary.opacity(near ? 0.42 : 0.1)),
                                   style: StrokeStyle(lineWidth: min(3, 0.8 + Double(l.weight) * 0.22), lineCap: .round, dash: guess ? [2, 5] : []))
                        let phase = still ? 0.5 : (t.date.timeIntervalSinceReferenceDate / 3).truncatingRemainder(dividingBy: 1)
                        for (count, from, to) in owing ? [(l.owes, a, b), (l.owed, b, a)] : [] {
                            for i in 0..<min(3, count) {
                                let k = (phase + Double(i) * 0.16).truncatingRemainder(dividingBy: 1)
                                let p = CGPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k)
                                ctx.fill(Path(CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(Theme.ink.opacity(near ? 1 : 0.2)))
                            }
                        }
                    }
                }
            }
            .accessibilityHidden(true)
            if let me = at[PeopleGraph.me] {
                Text("Вы").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.paper)
                    .frame(width: 46, height: 46).background(Theme.ink, in: PixelRect.round).position(me)
            }
            ForEach(nodes) { n in
                if let p = at[n.id] { bubble(n, links).position(x: p.x, y: p.y + 9) }
            }
        }
    }

    private func bubble(_ n: PeopleGraph.Node, _ links: [PeopleGraph.Link]) -> some View {
        let on = selected == n.id
        let near = selected == nil || on || links.contains { ($0.a == n.id && $0.b == selected) || ($0.b == n.id && $0.a == selected) }
        let side = 32 + min(12, Double(n.recordings) * 2)
        let shape = PixelRect(radius: n.kind == .person ? .infinity : 6, cell: 3)
        return Button { selected = on ? nil : n.id } label: {
            VStack(spacing: 3) {
                Text(n.name.prefix(1).uppercased())
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(on ? Theme.paper : Theme.ink)
                    .frame(width: side, height: side)
                    .background(on ? Theme.ink : Theme.paper, in: shape)
                    .overlay(shape.strokeBorder(on ? Theme.ink : Color.primary.opacity(0.35), lineWidth: 1))
                Text(n.name).font(.caption2).lineLimit(1).frame(maxWidth: 84).padding(.horizontal, 3).background(Theme.paper.opacity(0.8))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(near ? 1 : 0.35)
        .accessibilityLabel("\(n.name), записей: \(n.recordings), связей: \(links.filter { $0.a == n.id || $0.b == n.id }.count)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func details(_ n: PeopleGraph.Node) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(n.name).font(.headline)
                if !n.detail.isEmpty { Text(n.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: 12)
                if n.kind == .person {
                    NavigationLink { PersonView(ref: PersonRef(name: n.name)) } label: { Text("Открыть →").font(.subheadline).contentShape(.rect) }.buttonStyle(.plain)
                }
            }
            .padding(.bottom, 4)
            ForEach(app.graph.links(of: n.id).prefix(5)) { LinkRow(link: $0, from: n.id) }
        }
        .transition(.opacity)
    }
}

/// One connection with the words it rests on; a guess can be agreed with or thrown out.
struct LinkRow: View {
    var link: PeopleGraph.Link
    var from: String
    @Environment(AppModel.self) private var app

    var body: some View {
        let other = link.other(from)
        HStack(alignment: .top, spacing: 12) {
            if let e = link.evidence.first { PlayQuote(evidence: e) }
            VStack(alignment: .leading, spacing: 3) {
                Text(app.graph.name(other).capitalizedFirst).font(.body.weight(.medium))
                Text(facts(other)).font(.caption).foregroundStyle(.secondary)
                if let e = link.evidence.first {
                    Text("«\(PromiseFinder.tidy(e.quote))»").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if other != PeopleGraph.me, from != PeopleGraph.me {
                if link.confirmed {
                    Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary).frame(width: 30, height: 30).accessibilityLabel("Подтверждено")
                } else {
                    mark("checkmark", loc("Связь верна"), .yes)
                }
                mark("xmark", loc("Убрать связь"), .no)
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func mark(_ symbol: String, _ label: String, _ v: GraphAnswer.Verdict) -> some View {
        Button { app.answerLink(link, v) } label: {
            Image(systemName: symbol).font(.caption).frame(width: 30, height: 30).overlay(PixelRect.round.strokeBorder(Theme.outline, lineWidth: Theme.stroke)).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func facts(_ other: String) -> String {
        var out: [String] = []
        if link.talks > 0 { out.append(loc("\(link.talks) голосовых")) }
        if link.mentions > 0 { out.append(loc("\(link.mentions) упоминаний")) }
        if link.together > 0 { out.append(loc("вместе \(link.together) раз")) }
        if Blocks.shared.tasks, link.owes + link.owed > 0 { out.append(loc("\(link.owes + link.owed) обещаний")) }
        return out.joined(separator: " · ")
    }
}
