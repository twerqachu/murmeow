import SwiftUI

/// The summary in the user's own words. What they change teaches the model, see `AppModel.rewriteSummary`.
struct SummaryEditSheet: View {
    var recording: Recording
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var tldr: String
    @State private var points: [Point]
    @FocusState private var focus: UUID?

    private struct Point: Identifiable { var id = UUID(); var text: String }

    init(recording: Recording) {
        self.recording = recording
        _tldr = State(initialValue: recording.analysis?.tldr ?? "")
        _points = State(initialValue: (recording.analysis?.summary ?? []).map { Point(text: $0) })
    }

    private var summary: [String] { points.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
    private var isChanged: Bool { tldr.trimmingCharacters(in: .whitespacesAndNewlines) != recording.analysis?.tldr || summary != recording.analysis?.summary }
    private var isEmpty: Bool { tldr.allSatisfy(\.isWhitespace) && summary.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("О чём эта запись", text: $tldr, axis: .vertical).lineLimit(2...10)
                } header: { Text("Коротко") }
                Section {
                    ForEach($points) { $p in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            TextField("Пункт", text: $p.text, axis: .vertical).focused($focus, equals: p.id)
                            Button { withAnimation(Theme.motion) { points.removeAll { $0.id == p.id } } } label: { Image(systemName: "xmark").font(.caption) }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Убрать пункт")
                        }
                    }
                    Button { let p = Point(text: ""); points.append(p); focus = p.id } label: { Label("Добавить пункт", systemImage: "plus") }
                } header: { Text("Главное") } footer: {
                    Text("Ваш текст останется и после нового анализа. Если вы убрали или исправили имя, модель запомнит ошибку и перечитает запись.")
                }
                if recording.analysis?.own != nil {
                    Section { Button("Вернуть текст модели") { app.restoreSummary(of: recording); dismiss() } }
                }
            }
            .formStyle(.grouped)
            #if os(macOS)
            .textFieldStyle(.plain)
            .labelsHidden()
            #endif
            .navigationTitle("Краткое содержание")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { app.rewriteSummary(of: recording, tldr: tldr, summary: summary); dismiss() }.disabled(!isChanged || isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(width: 520, height: 560)
        #endif
    }
}
