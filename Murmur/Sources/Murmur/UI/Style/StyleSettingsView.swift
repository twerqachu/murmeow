import SwiftUI

/// "Опишите, каким должно быть приложение" → local LLM → AppStyle. Everything is also editable by hand.
struct StyleSettingsView: View {
    @Environment(ProcessingCenter.self) private var processing
    @State private var prompt = ""
    @State private var working = false
    @State private var error: String?
    @State private var previous: AppStyle?
    private var store: StyleStore { .shared }

    private let examples = [
        loc("Тёплый, как бумажный блокнот, шрифт с засечками"),
        loc("Тёмно-синий акцент, крупнее текст"),
        loc("Скрой психолога и доктора, оставь только задачи"),
        loc("Верни всё как было"),
    ]

    var body: some View {
        Form {
            Section {
                TextField("", text: $prompt, prompt: Text("Например: спокойный зелёный, моноширинный шрифт, без тегов"), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(2...5)
                    .disabled(working)
                    .onSubmit(apply)
                HStack {
                    if working {
                        ProgressView().controlSize(.small)
                        Text("Модель подбирает стиль…").foregroundStyle(.secondary)
                    } else if let previous {
                        Button("Отменить") { store.set(previous); self.previous = nil }
                    }
                    Spacer()
                    Button("Применить", action: apply)
                        .buttonStyle(.ink)
                        .disabled(working || prompt.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
                if !store.style.note.isEmpty, !working {
                    Text(store.style.note).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Опишите словами")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Модель меняет цвета, шрифт, размер текста и скрывает функции.")
                    FlowLayout(spacing: 6) {
                        ForEach(examples, id: \.self) { ex in
                            Button(ex) { prompt = ex }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .overlay(PixelRect.pill.strokeBorder(Theme.outline))
                        }
                    }
                }
            }

            Section("Вручную") {
                Picker("Шрифт", selection: binding(\.font)) {
                    ForEach(AppStyle.FontChoice.allCases) { Text($0.title).tag($0) }
                }
                LabeledContent("Размер текста") {
                    Slider(value: binding(\.textScale), in: 0.85...1.3, step: 0.05).frame(maxWidth: 220)
                }
                colorRow(loc("Акцент"), hex: \.accentHex, fallback: .primary)
                colorRow(loc("Фон"), hex: \.backgroundHex, fallback: .white)
            }

            Section("Показывать") {
                ForEach(AppStyle.Feature.allCases.filter { Blocks.shared.tasks || ![.openItems, .tasks, .followUps].contains($0) }) { f in
                    Toggle(f.title, isOn: Binding(
                        get: { !store.style.hidden.contains(f) },
                        set: { on in store.update { if on { $0.hidden.remove(f) } else { $0.hidden.insert(f) } } }))
                }
            }

            Section {
                Button("Сбросить к монохрому") { previous = store.style; store.set(.default) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Внешний вид")
    }

    private func apply() {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !working else { return }
        let lower = text.lowercased()
        if lower.contains("как было") || lower.contains("сброс") || lower == "по умолчанию" || lower.contains("as it was") || lower.contains("reset") || lower == "default" {
            previous = store.style; store.set(.default); prompt = ""; return
        }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let engine = try await processing.languageEngineForPrompt()
                let s = try await StyleDesigner.design(from: text, current: store.style, engine: engine)
                previous = store.style
                withAnimation(Theme.slow) { store.set(s) }
                prompt = ""
            } catch let e as LLMError {
                error = e.localizedDescription
            } catch {
                self.error = loc("Не получилось: \(error.localizedDescription)")
            }
        }
    }

    private func binding<T>(_ kp: WritableKeyPath<AppStyle, T>) -> Binding<T> {
        Binding(get: { store.style[keyPath: kp] }, set: { v in store.update { $0[keyPath: kp] = v } })
    }

    private func colorRow(_ title: String, hex: WritableKeyPath<AppStyle, String?>, fallback: Color) -> some View {
        HStack {
            ColorPicker(title, selection: Binding(
                get: { store.style[keyPath: hex].flatMap(Color.init(hex:)) ?? fallback },
                set: { c in store.update { $0[keyPath: hex] = c.hexString } }), supportsOpacity: false)
            if store.style[keyPath: hex] != nil {
                Button("Системный") { store.update { $0[keyPath: hex] = nil } }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
    }
}

/// Feedback collected for the future recommendation model.
struct FeedbackSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var dataset: URL?
    @State private var count = FeedbackLog.count
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Оценок и правок", value: "\(count)")
                ShareLink(item: FeedbackLog.url, preview: SharePreview("feedback.jsonl")) {
                    Label("Экспорт JSONL", systemImage: "square.and.arrow.up")
                }
                .disabled(count == 0)
                Button("Очистить", role: .destructive) { confirmClear = true }.disabled(count == 0)
            } footer: {
                Text("👍/👎, выполненные задачи и удалённые теги и сущности записываются. Модель анализа уже учитывает их в подсказке, а экспорт можно использовать для дообучения модели рекомендаций.")
            }
            EntityModelSection()
            Section {
                LabeledContent("Людей и названий", value: "\(app.graph.nodes.count)")
                LabeledContent("Связей", value: "\(app.graph.links.count)")
                LabeledContent("Ваших ответов", value: "\(GraphStore.shared.answers.values.filter { $0.verdict != .later }.count)")
                if let dataset {
                    ShareLink(item: dataset, preview: SharePreview("murmur-dataset.jsonl")) {
                        Label("Экспорт датасета", systemImage: "square.and.arrow.up")
                    }
                }
            } header: {
                Text("Датасет связей")
            } footer: {
                Text("Кто с кем говорил, кто кого упоминал, кто что обещал — с цитатами и вашими ответами на вопросы «Всё ли так?». Одна строка JSON на факт.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Данные для обучения")
        .onAppear { count = FeedbackLog.count; dataset = app.exportDataset() }
        .confirmationDialog("Удалить все оценки?", isPresented: $confirmClear) {
            Button("Удалить", role: .destructive) { FeedbackLog.clear(); count = 0 }
        }
    }
}

extension Color {
    var hexString: String? {
        #if os(macOS)
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        let (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
        #else
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        #endif
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}
