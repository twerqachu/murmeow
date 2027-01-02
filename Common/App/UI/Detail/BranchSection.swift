import SwiftData
import SwiftUI

/// On the page of a recording: what was asked about it and added to it, drawn like branches in git. The question that
/// is still open is answered right here. An answer's own page shows the same picture from the first recording on.
struct BranchSection: View {
    var recording: Recording
    @Environment(AppModel.self) private var app
    @Query(filter: #Predicate<Recording> { $0.replyToData != nil }, sort: \.createdAt) private var replies: [Recording]

    var body: some View {
        let found = replies.compactMap { r in r.replyTo.map { Branch.Reply(id: r.id, to: $0, date: r.createdAt) } }
        let branch = Branch(from: root(found), replies: found, adding: recording.transcriptData == nil ? nil : recording.id, open: app.openQuestion(about:))
        if branch.rows.count > 1 {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle(title: loc("Вопросы и дополнения"), symbol: "")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(branch.rows) { BranchRow(row: $0, lanes: branch.lanes, current: recording.id) }
                }
            }
            .animation(Theme.motion, value: branch.rows.map(\.id))
        }
    }

    /// The recording it all began with.
    private func root(_ found: [Branch.Reply]) -> UUID {
        let parents = Dictionary(found.map { ($0.id, $0.to.recordingID) }, uniquingKeysWith: { a, _ in a })
        var id = recording.id, met: Set<UUID> = [id]
        while let up = parents[id], met.insert(up).inserted, app.recording(up) != nil { id = up }
        return id
    }
}

private struct BranchRow: View {
    var row: Branch.Row
    var lanes: Int
    /// The recording whose page this is.
    var current: UUID
    @Environment(AppModel.self) private var app
    @Environment(ProcessingCenter.self) private var processing
    /// The middle of the first line of text.
    #if os(iOS)
    @ScaledMetric(relativeTo: .subheadline) private var middle = 10
    #else
    @ScaledMetric(relativeTo: .subheadline) private var middle = 7
    #endif
    private static let step: CGFloat = 18

    var body: some View {
        content
            .multilineTextAlignment(.leading)
            .padding(.bottom, row.down || row.parentDown || !row.passing.isEmpty ? 18 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, CGFloat(lanes) * Self.step + 6)
            .background(alignment: .leading) { lines.frame(width: CGFloat(lanes) * Self.step).accessibilityHidden(true) }
            .transition(.opacity)
    }

    @ViewBuilder private var content: some View {
        switch row.kind {
        case .start(let id):
            if let r = app.recording(id) {
                page(id) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(id == current ? loc("Эта запись") : r.shownTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                        meta(r)
                    }
                }
            }
        case .question(let q):
            question(QuestionTranslations.shared.shown(q))
        case .open(let q):
            VStack(alignment: .leading, spacing: 12) {
                question(QuestionTranslations.shared.shown(q.text), isOpen: true)
                // Elsewhere it is only shown: it is asked on the page it is about.
                if q.recording == current { AnswerField(question: q).id(q.id) }
            }
        case .add(let id): if let r = app.recording(id) { AddContext(recording: r) }
        case .answer(let id, let q):
            if let r = app.recording(id) {
                page(id) {
                    VStack(alignment: .leading, spacing: 3) {
                        meta(r)
                        said(r, to: q)
                    }
                }
            }
        }
    }

    @ViewBuilder private func page(_ id: UUID, @ViewBuilder _ label: () -> some View) -> some View {
        if id == current { label() } else {
            NavigationLink { RecordingPage(id: id) } label: { label().frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }.buttonStyle(.plain)
        }
    }

    private func question(_ text: String, isOpen: Bool = false) -> some View {
        Text(text).font(.subheadline.weight(.medium)).foregroundStyle(isOpen ? .primary : .secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func meta(_ r: Recording) -> some View { RecordingMeta(date: r.createdAt, duration: r.hasAudio ? r.duration : nil) }

    @ViewBuilder private func said(_ r: Recording, to q: ReplyTarget) -> some View {
        let fact = FollowUpStore.shared[q.recordingID]?.questions.first { $0.answer == r.id }?.fact
        if let text = fact ?? r.transcript?.plainText, !text.isEmpty {
            Text(text).font(.reading).lineLimit(6)
        } else if let stage = processing.stage(for: r.id) {
            ShimmerText(text: stage.label)
        } else {
            Text("Не расшифровано").foregroundStyle(.tertiary)
        }
    }

    // MARK: Lines

    private var isFilled: Bool {
        switch row.kind {
        case .start, .answer: true
        case .question, .open, .add: false
        }
    }

    private var isCurrent: Bool {
        switch row.kind {
        case .start(let id), .answer(let id, _): id == current
        case .question, .open, .add: false
        }
    }

    private var lines: some View {
        Canvas { ctx, size in
            let ink = GraphicsContext.Shading.color(Theme.ink), pale = GraphicsContext.Shading.color(Theme.ink.opacity(0.35))
            let y = middle.rounded(), w = Theme.stroke
            func x(_ lane: Int) -> CGFloat { CGFloat(lane) * Self.step + 8 }
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Path { Path(CGRect(x: x, y: y, width: w, height: h)) }
            func down(_ lane: Int, _ from: CGFloat, _ to: CGFloat) { ctx.fill(rect(x(lane) - w / 2, from, w, to - from), with: pale) }
            for l in row.passing { down(l, 0, size.height) }
            if row.lane > 0 {
                down(row.lane - 1, 0, row.parentDown ? size.height : y + w / 2)
                ctx.fill(rect(x(row.lane - 1) + w / 2, y - w / 2, Self.step - w / 2 - 5, w), with: pale)
            }
            if row.up { down(row.lane, 0, y - 5) }
            if row.down { down(row.lane, y + 5, size.height) }
            // A square without its corners, as round as squares get.
            func dot(_ r: CGFloat, _ s: GraphicsContext.Shading) {
                var p = rect(x(row.lane) - r, y - r + 2, r * 2, r * 2 - 4)
                p.addPath(rect(x(row.lane) - r + 2, y - r, r * 2 - 4, r * 2))
                ctx.fill(p, with: s)
            }
            if isCurrent { dot(8, ink); dot(6, .color(Theme.paper)); dot(4, ink) } else {
                dot(5, ink)
                if !isFilled { ctx.fill(rect(x(row.lane) - 3, y - 3, 6, 6), with: .color(Theme.paper)) }
            }
        }
    }
}

/// Says more about a recording than was said in it: in writing or by voice, whenever it comes to mind.
private struct AddContext: View {
    var recording: Recording
    @Environment(AppModel.self) private var app
    @State private var writing = false
    @State private var speaking = false

    var body: some View {
        Button { writing = true } label: { Label("Добавить контекст", systemImage: "plus").font(.subheadline.weight(.medium)).contentShape(.rect) }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            // Their own, so that they also open over a recording that is itself in a sheet.
            .sheet(isPresented: $writing, onDismiss: { speaking = app.voiceReply != nil }) { ReplySheet(target: .context(of: recording)) }
            #if os(iOS)
            .fullScreenCover(isPresented: $speaking, onDismiss: { app.voiceReply = nil }) { RecorderView() }
            #else
            .sheet(isPresented: $speaking, onDismiss: { app.voiceReply = nil }) { RecorderView().frame(width: 520, height: 680) }
            #endif
    }
}

/// Answers an open question where it stands: in writing, by voice, or not at all.
private struct AnswerField: View {
    var question: OpenQuestion
    @Environment(AppModel.self) private var app
    @State private var text = ""
    @State private var speaking = false
    #if os(macOS)
    /// The first field of a window takes the keyboard by itself, and the page is opened to be read.
    @State private var isReady = false
    #endif
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var target: ReplyTarget {
        ReplyTarget(recordingID: question.recording, kind: question.kind, text: question.text, sourceTitle: app.recording(question.recording)?.title ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Ваш ответ", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.reading)
                .lineLimit(1...8)
                .focused($focused)
                #if os(macOS)
                .disabled(!isReady)
                .task { try? await Task.sleep(for: .milliseconds(400)); isReady = true }
                #endif
                .padding(12)
                .overlay { Theme.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke) }
            HStack(spacing: 10) {
                if trimmed.isEmpty {
                    Button { focused = false; app.voiceReply = target; speaking = true } label: { Label("Голосом", systemImage: "mic") }.buttonStyle(.ink).fixedSize()
                } else {
                    Button("Ответить") { focused = false; app.saveReply(trimmed, to: target) }
                        .buttonStyle(.ink).fixedSize().keyboardShortcut(.return, modifiers: .command)
                }
                Spacer(minLength: 0)
                Button("Пропустить") { withAnimation(Theme.motion) { app.skip(question) } }
                    .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary).fixedSize()
            }
        }
        // Its own, so that it also opens over a recording that is itself in a sheet.
        #if os(iOS)
        .fullScreenCover(isPresented: $speaking, onDismiss: { app.voiceReply = nil }) { RecorderView() }
        #else
        .sheet(isPresented: $speaking, onDismiss: { app.voiceReply = nil }) { RecorderView().frame(width: 520, height: 680) }
        #endif
    }
}
