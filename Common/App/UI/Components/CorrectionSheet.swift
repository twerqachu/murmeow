import SwiftData
import SwiftUI

/// A name, tag or emotion the user wants to put right.
struct CorrectionTarget: Identifiable, Hashable {
    var id: String { field.rawValue + ":" + name + (recordingID?.uuidString ?? "") }
    var field: CorrectionField
    var name: String
    var kind: RecordingAnalysis.EntityKind?
    var detail = ""
    /// Set when opened from a recording: deleting can then be limited to it.
    var recordingID: UUID?
}

/// Rename, retype, describe, merge or delete. Every change is remembered for future analyses.
struct CorrectionSheet: View {
    var target: CorrectionTarget
    /// Names of the same sort already in the library, for merging duplicates.
    var others: [String]
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var detail: String
    @State private var kind: RecordingAnalysis.EntityKind
    @State private var fixText: Bool?
    @State private var askDelete = false

    init(target: CorrectionTarget, others: [String]) {
        self.target = target
        self.others = others
        _name = State(initialValue: target.name)
        _detail = State(initialValue: target.detail)
        _kind = State(initialValue: target.kind ?? .other)
    }

    private var trimmed: String { name.trimmingCharacters(in: CharacterSet(charactersIn: "# \n\t")) }
    private var renamed: Bool { trimmed != target.name }
    private var changed: Bool { renamed || detail != target.detail || (target.kind != nil && kind != target.kind) }
    private var fixesText: Bool { !CorrectionBook.isPronoun(target.name) && fixText ?? CorrectionBook.looksMisheard(target.name, trimmed) }

    private var suggestions: [String] {
        let typed = renamed ? CorrectionBook.key(trimmed) : ""
        return others.filter { $0 != target.name && $0 != trimmed && (typed.isEmpty || CorrectionBook.key($0).contains(typed)) }.prefix(8).map(\.self)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(target.field == .tag ? "Тег" : target.field == .emotion ? "Эмоция" : "Что исправить")
                    .font(.title3.weight(.semibold))
                field(loc("Название"), text: $name)
                if !suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Или объединить с").font(.caption).foregroundStyle(.secondary)
                        FlowLayout(spacing: 6) {
                            ForEach(suggestions, id: \.self) { s in
                                Button { name = s } label: { Chip(text: s) }.buttonStyle(.plain)
                            }
                        }
                    }
                }
                if target.field == .entity {
                    field(kind == .person ? loc("Кто это") : loc("Что это"), text: $detail)
                    Picker("Тип", selection: $kind) {
                        ForEach(RecordingAnalysis.EntityKind.allCases) { Text($0.title).tag($0) }
                    }
                    .font(.subheadline)
                    if renamed, !CorrectionBook.isPronoun(target.name) {
                        Toggle(isOn: Binding(get: { fixesText }, set: { fixText = $0 })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Исправить и в тексте").font(.subheadline)
                                Text("Если слово неверно распознано").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                HStack {
                    Button("Удалить") { if target.recordingID == nil { delete(everywhere: true) } else { askDelete = true } }
                        .buttonStyle(.bordered)
                    Spacer()
                    Button("Сохранить") {
                        app.correct(target, name: trimmed, kind: kind, detail: detail.trimmingCharacters(in: .whitespacesAndNewlines), inText: renamed && fixesText)
                        dismiss()
                    }
                    .buttonStyle(.ink)
                    .disabled(trimmed.isEmpty || !changed)
                    .keyboardShortcut(.return, modifiers: .command)
                }
                Text("Изменится во всех записях. Модель запомнит и не повторит эту ошибку.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.paper.ignoresSafeArea())
        .confirmationDialog("Удалить «\(target.name)»?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Только из этой записи") { delete(everywhere: false) }
            Button("Везде и больше не находить", role: .destructive) { delete(everywhere: true) }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(width: 460, height: target.field == .entity ? 460 : 320)
        #endif
    }

    private func delete(everywhere: Bool) {
        app.forget(target, everywhere: everywhere)
        dismiss()
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, text: text)
                .textFieldStyle(.plain)
                .font(.reading)
                .padding(12)
                .overlay { Theme.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke) }
        }
    }
}

/// Everything the model has been taught by corrections.
struct CorrectionsView: View {
    private var store: CorrectionStore { .shared }
    @Query(filter: #Predicate<Recording> { $0.analysisData != nil }) private var recordings: [Recording]
    @State private var since = SummaryTaste.since

    var body: some View {
        let taste = SummaryTaste(recordings.compactMap { $0.analysis?.own }, since: since).lines
        Form {
            if !taste.isEmpty {
                Section {
                    ForEach(taste, id: \.self) { Text($0) }
                    Button("Забыть и начать заново") { SummaryTaste.since = .now; withAnimation(Theme.motion) { since = .now } }
                } header: { Text("Как писать содержание") } footer: { Text("Выведено из ваших правок краткого содержания.") }
            }
            if store.book.items.isEmpty {
                Text("Здесь появятся ваши исправления: имена, теги, правки содержания и всё, что вы переименовали или удалили.")
                    .foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(store.book.items.reversed()) { c in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(title(c))
                                Text(note(c)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Button { withAnimation(Theme.motion) { store.change { $0.remove(c.id) } } } label: {
                                Image(systemName: "xmark").font(.caption)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Забыть: \(title(c))")
                        }
                    }
                } footer: {
                    Text("Применяется к каждому новому анализу. Если убрать правило, старые записи не изменятся.")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background { AuroraBackground() }
        .navigationTitle("Работа над ошибками")
    }

    private func title(_ c: Correction) -> String {
        guard let to = c.to else { return loc("\(c.from) — не находить") }
        return to == c.from ? to : "\(c.from) → \(to)"
    }

    private func note(_ c: Correction) -> String {
        var parts = [c.field == .tag ? loc("тег") : c.field == .emotion ? loc("эмоция") : c.kind?.title.lowercased() ?? loc("имя или название")]
        if let d = c.detail, !d.isEmpty { parts.append(d) }
        if c.fixInText != nil { parts.append(loc("исправляется и в тексте")) }
        if c.recordingID != nil { parts.append(loc("только в одной записи")) }
        return parts.joined(separator: " · ")
    }
}
