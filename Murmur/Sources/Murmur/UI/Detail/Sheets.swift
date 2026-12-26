import SwiftUI

/// Re-run transcription with a different model and/or language. The previous transcript
/// stays in history and can be restored.
struct RetranscribeSheet: View {
    var recording: Recording
    @Environment(ModelManager.self) private var models
    @Environment(ProcessingCenter.self) private var processing
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Prefs.speechModel) private var defaultModel = ModelCatalog.defaultSpeechID
    @State private var modelID = ""
    @State private var language: SpeechLanguage = .ru
    @State private var thenAnalyze = true

    @ViewBuilder
    private func modelRow(_ m: ModelDescriptor) -> some View {
        let ready = models.isReady(m)
        let download = models.downloads[m.id]
        Button {
            modelID = m.id
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(m.name).foregroundStyle(.primary)
                        if m.isRecommended { Image(systemName: "star.fill").font(.caption2).foregroundStyle(Theme.amber) }
                    }
                    if let download {
                        ProgressView(value: download.fraction).tint(.primary)
                    } else {
                        Text(ready ? "\(m.subtitle)" : "\(m.subtitle) · скачается \(m.sizeLabel)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if modelID == m.id {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.violet)
                } else if ready {
                    Image(systemName: "arrow.down.circle.dotted").opacity(0)
                } else {
                    Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(models.speechModels.filter { !$0.isBuiltIn }) { m in modelRow(m) }
                } header: {
                    Text("Открытые модели")
                } footer: {
                    Text("Если модель не скачана, она загрузится автоматически перед распознаванием. GigaAM понимает только русский: другой язык распознает Whisper.")
                }
                Section("Системные") {
                    ForEach(models.speechModels.filter(\.isBuiltIn)) { m in modelRow(m) }
                }

                Section("Язык речи") {
                    Picker("Язык", selection: $language) {
                        ForEach(SpeechLanguage.allCases) { Text($0.label).tag($0) }
                    }
                }

                Section {
                    Toggle("Затем обновить анализ", isOn: $thenAnalyze)
                } footer: {
                    Text("Текущая версия текста сохранится в истории — её можно вернуть.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Распознать заново")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Запустить") {
                        processing.enqueue(recording, .transcribe(modelID: modelID, language: language))
                        if thenAnalyze { processing.enqueue(recording, .analyze) }
                        dismiss()
                    }
                    .disabled(modelID.isEmpty)
                }
            }
            .onAppear {
                modelID = defaultModel
                language = SpeechLanguage(rawValue: recording.requestedLanguage) ?? .ru
            }
        }
        .presentationDetents([.medium, .large])
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }
}

struct MarkdownPreviewSheet: View {
    var recording: Recording
    /// A name or date was tapped.
    var open: (EntityRef) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var raw = false

    var body: some View {
        let md = MarkdownExporter.markdown(for: recording)
        NavigationStack {
            ScrollView {
                Group {
                    if raw {
                        Text(md).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    } else {
                        MarkdownText(markdown: md).linksNames(of: recording, open: open)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Markdown")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Picker("Вид", selection: $raw) {
                        Image(systemName: "eye").tag(false)
                        Image(systemName: "chevron.left.forwardslash.chevron.right").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { copyToClipboard(md) } label: { Image(systemName: "doc.on.doc") }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 640)
        #endif
    }
}

/// Lightweight block-level Markdown renderer (headings, quotes, lists, checkboxes, rules).
struct MarkdownText: View {
    var markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(markdown.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                row(line)
            }
        }
    }

    @ViewBuilder
    private func row(_ line: String) -> some View {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty {
            Spacer().frame(height: 2)
        } else if t.hasPrefix("### ") {
            Text(inline(String(t.dropFirst(4)))).font(.headline).padding(.top, 4)
        } else if t.hasPrefix("## ") {
            Text(inline(String(t.dropFirst(3)))).font(.title3.weight(.bold)).padding(.top, 8)
        } else if t.hasPrefix("# ") {
            Text(inline(String(t.dropFirst(2)))).font(.system(size: 28, weight: .semibold))
        } else if t.hasPrefix("> ") {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Theme.brandGradient).frame(width: 4)
                LinkedText(inline(String(t.dropFirst(2)))).italic()
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if t.hasPrefix("- [ ] ") || t.hasPrefix("- [x] ") {
            Label { LinkedText(inline(String(t.dropFirst(6)))) } icon: { Image(systemName: t.hasPrefix("- [x]") ? "checkmark.square.fill" : "square") }
        } else if t.hasPrefix("- ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("—").foregroundStyle(.tertiary)
                LinkedText(inline(String(t.dropFirst(2))))
            }
        } else if t == "---" {
            Divider()
        } else if t.hasPrefix("_") || t.hasPrefix("📅") {
            Text(inline(t)).foregroundStyle(.secondary)
        } else {
            LinkedText(inline(t))
        }
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
