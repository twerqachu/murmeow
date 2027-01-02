import SwiftUI

/// What the recording is about and what is to be done come first, then `extras` (the picture, the questions, the notebooks),
/// and the details last.
struct SummarySection<Extras: View>: View {
    @Bindable var recording: Recording
    var tint: Color
    var rewrite: () -> Void
    @ViewBuilder var extras: Extras
    @Environment(AudioPlayer.self) private var player
    @Environment(AppModel.self) private var app
    @State private var newTag = ""
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .caption) private var tagWidth = 90
    @ScaledMetric(relativeTo: .subheadline) private var timeWidth = 44
    private var style: StyleStore { .shared }

    var body: some View {
        if let a = recording.analysis {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 14) {
                    if !a.summary.isEmpty { bullets(a) }
                    Button(action: rewrite) { Label("Исправить содержание", systemImage: "pencil").font(.subheadline).foregroundStyle(.secondary).contentShape(.rect) }
                        .buttonStyle(.plain)
                }
                promises
                if !a.actionItems.isEmpty && !style.isHidden(.tasks) && Blocks.shared.tasks { tasks(loc("Задачи"), kind: .action, items: a.actionItems) }
                if !a.followUps.isEmpty && !style.isHidden(.followUps) && Blocks.shared.tasks { tasks(loc("Фоллоуапы"), kind: .followUp, items: a.followUps) }
                extras
                if !a.keyMoments.isEmpty && !style.isHidden(.moments) { moments(a) }
                if !a.entities.isEmpty && !style.isHidden(.entities) { entities(a) }
                if !style.isHidden(.tags) { tags(a) }
                footer(a)
            }
        } else {
            promises
            CallToAction(recording: recording, tint: tint)
            extras
        }
    }

    // MARK: Sections

    private func bullets(_ a: RecordingAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: loc("Главное"), symbol: "")
            ForEach(a.summary, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("—").foregroundStyle(.secondary)
                    LinkedText(item).font(.reading).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var promises: some View {
        let all = recording.promises
        if !all.isEmpty, Blocks.shared.tasks {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: loc("Обещания"), symbol: "").padding(.bottom, 4)
                ForEach(all) { PromiseRow(recording: recording, promise: $0) }
                let names = all.map(\.person).filter { !$0.isEmpty }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                FlowLayout(spacing: 14) {
                    ForEach(names, id: \.self) { n in
                        NavigationLink { PersonView(ref: PersonRef(name: n)) } label: { Text("Всё про: \(n) →").font(.subheadline).foregroundStyle(.secondary).contentShape(.rect) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    private func tasks(_ title: String, kind: ItemKind, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle(title: title, symbol: "").padding(.bottom, 4)
            ForEach(items, id: \.self) { TaskRow(recording: recording, kind: kind, text: $0) }
        }
    }

    private func moments(_ a: RecordingAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle(title: loc("Ключевые моменты"), symbol: "").padding(.bottom, 8)
            ForEach(a.keyMoments) { m in
                // Not a button: names inside the text have to be tapped on their own.
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(m.time.map { TimeFormat.short($0) } ?? "—")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: timeWidth, alignment: .leading)
                    LinkedText(m.text).font(.reading).multilineTextAlignment(.leading).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.bottom, 10)
                .contentShape(.rect)
                .onTapGesture { if let t = m.time, recording.hasAudio { player.seek(in: recording.audioURL, to: t, autoplay: true) } }
                .accessibilityAction(named: "Слушать с этого места") { if let t = m.time, recording.hasAudio { player.seek(in: recording.audioURL, to: t, autoplay: true) } }
            }
        }
    }

    private func entities(_ a: RecordingAnalysis) -> some View {
        let groups = RecordingAnalysis.EntityKind.allCases.compactMap { kind -> (RecordingAnalysis.EntityKind, [RecordingAnalysis.Entity])? in
            let items = a.entities.filter { $0.kind == kind }
            return items.isEmpty ? nil : (kind, items)
        }
        return VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: loc("Сущности"), symbol: "")
            ForEach(groups, id: \.0) { kind, items in
                // Beside large names there is no room for the word.
                let row = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
                row {
                    Text(kind.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 120, maxWidth: textSize.isAccessibilitySize ? nil : 120, alignment: .leading)
                    FlowLayout(spacing: 6) {
                        ForEach(items) { e in
                            RemovableChip(text: e.name, help: e.detail.isEmpty ? nil : e.detail, onEdit: { app.correcting = target(e) }) {
                                app.forget(target(e), everywhere: false)
                            }
                        }
                    }
                }
            }
        }
    }

    private func tags(_ a: RecordingAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: loc("Теги"), symbol: "")
            FlowLayout(spacing: 6) {
                ForEach(a.tags, id: \.self) { tag in
                    RemovableChip(text: "#" + tag, onEdit: { app.correcting = target(tag) }) { app.forget(target(tag), everywhere: false) }
                }
                TextField("добавить", text: $newTag)
                    .textFieldStyle(.plain)
                    .font(.caption)
                    .frame(width: tagWidth)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .overlay(Capsule(style: .circular).strokeBorder(Theme.outline, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                    .onSubmit(addTag)
            }
        }
    }

    private func footer(_ a: RecordingAnalysis) -> some View {
        HStack(spacing: 8) {
            Text(a.modelName).eyebrow().foregroundStyle(.tertiary)
            Spacer()
            Text("Анализ полезен?").font(.caption).foregroundStyle(.secondary)
            RatingButtons(recording: recording, kind: .analysis, text: recording.id.uuidString)
        }
        .padding(.top, 4)
    }

    // MARK: Edits (each one is also a training signal)

    private func target(_ tag: String) -> CorrectionTarget { .init(field: .tag, name: tag, recordingID: recording.id) }

    private func target(_ e: RecordingAnalysis.Entity) -> CorrectionTarget {
        .init(field: .entity, name: e.name, kind: e.kind, detail: e.detail, recordingID: recording.id)
    }

    private func addTag() {
        let tag = newTag.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "#", with: "")
        newTag = ""
        guard !tag.isEmpty, var a = recording.analysis, !a.tags.contains(tag) else { return }
        withAnimation(Theme.motion) {
            a.tags.append(tag)
            recording.analysis = a
        }
        CorrectionStore.shared.change { $0.welcome(.tag, tag) }
        FeedbackLog.log(.tag, tag, .added, recording: recording)
    }
}

/// Shown before the recording has been transcribed/analyzed.
struct CallToAction: View {
    var recording: Recording
    var tint: Color
    @Environment(ProcessingCenter.self) private var processing

    var body: some View {
        let hasTranscript = recording.transcript != nil
        VStack(spacing: 14) {
            Text(hasTranscript ? "Сделать сводку и анализ" : "Расшифровать и проанализировать")
                .font(.title3.weight(.semibold))
            Text((Blocks.shared.tasks ? loc("Сводка, задачи, фоллоуапы,") : loc("Сводка,")) + loc(" сущности и взгляд психолога, доктора и собеседника."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                processing.enqueue(recording, hasTranscript ? .analyze : .full)
            } label: {
                Text("Начать")
            }
            .buttonStyle(.ink)
            .disabled(processing.stage(for: recording.id) != nil)
        }
        .frame(maxWidth: .infinity)
        .glassCard(padding: 28)
    }
}

/// Simple wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
        return CGSize(width: width, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}
