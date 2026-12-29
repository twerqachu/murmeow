import SwiftUI
import UniformTypeIdentifiers

struct ModelsView: View {
    @Environment(ModelManager.self) private var models
    @AppStorage(Prefs.speechModel) private var speechID = ModelCatalog.defaultSpeechID
    @AppStorage(Prefs.languageModel) private var languageID = ModelCatalog.defaultLanguageID
    @AppStorage(Prefs.cellularDownloads) private var cellular = false
    @State private var showAdd = false
    @State private var showFileImport = false
    @State private var pendingDelete: ModelDescriptor?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                storageHeader
                Toggle(isOn: $cellular) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Скачивать по мобильной сети")
                        Text("Модели большие. Пока выключено, загрузка ждёт Wi‑Fi.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onChange(of: cellular) { models.networkRuleChanged() }
                .glassCard(padding: 14)
                if let error = models.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .glassCard(padding: 14)
                }
                section(title: loc("Распознавание речи"), subtitle: loc("Превращает голос в текст"), symbol: "waveform", tint: Theme.teal,
                        items: models.speechModels, selected: $speechID)
                // They come by themselves and are listed only to be seen and deleted.
                ForEach(ModelCatalog.tinyPacks.filter { models.isReady($0) || models.downloads[$0.id] != nil || models.partials[$0.id] != nil }) { m in
                    ModelCard(model: m, isActive: false, tint: Theme.teal) { withAnimation(Theme.motion) { speechID = ModelCatalog.tinyID } } onDelete: { pendingDelete = m }
                }
                section(title: loc("Языковые модели"), subtitle: loc("TL;DR, заголовок, настроение, люди и анализ"), symbol: "sparkles", tint: Theme.violet,
                        items: models.languageModels, selected: $languageID)
                section(title: loc("Рисование"), subtitle: loc("Картинка по смыслу записи"), symbol: "paintbrush", tint: Theme.violet,
                        items: ModelCatalog.image + [ModelCatalog.retiredImage].filter(models.isReady), selected: .constant(ModelCatalog.defaultImageID))
                NavigationLink { LicensesView() } label: { Label("Лицензии и правила моделей", systemImage: "doc.text") }.buttonStyle(.bordered)
                Text("Чей голос в записи, определяют модели pyannote и SpeakerKit (Argmax), лицензия CC BY 4.0. Они уже в приложении.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 40)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background { AuroraBackground(tint: Theme.teal) }
        .navigationTitle("Модели")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { showAdd = true } label: { Label("С Hugging Face…", systemImage: "face.smiling") }
                    Button { showFileImport = true } label: { Label("Файл .gguf из «Файлов»", systemImage: "folder") }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showAdd) { AddModelSheet() }
        .fileImporter(isPresented: $showFileImport, allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data, .data]) { result in
            if case .success(let url) = result {
                do { try models.importGGUF(from: url) } catch { models.lastError = error.localizedDescription }
            }
        }
        .confirmationDialog("Удалить модель?", isPresented: .init(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                if let m = pendingDelete {
                    models.delete(m)
                    if speechID == m.id { speechID = ModelCatalog.appleSpeechID }
                    if languageID == m.id { languageID = ModelCatalog.appleIntelligenceID }
                }
                pendingDelete = nil
            }
        } message: {
            Text(pendingDelete.map { loc("«\($0.name)» будет удалена. Её можно скачать снова.") } ?? "")
        }
    }

    private var storageHeader: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Скачанные модели").font(.headline)
                Text("Загружено: \(models.totalInstalledBytes.formattedBytes) · \(models.installed.count) шт.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .glassCard()
        .padding(.top, 8)
    }

    private func section(title: String, subtitle: String, symbol: String, tint: Color, items: [ModelDescriptor], selected: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                SectionTitle(title: title, symbol: symbol, tint: tint)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(items) { m in
                ModelCard(model: m, isActive: selected.wrappedValue == m.id, tint: tint) {
                    withAnimation(Theme.motion) { selected.wrappedValue = m.id }
                } onDelete: {
                    pendingDelete = m
                }
            }
        }
    }
}

struct ModelCard: View {
    var model: ModelDescriptor
    var isActive: Bool
    var tint: Color
    var onSelect: () -> Void
    var onDelete: () -> Void
    @Environment(ModelManager.self) private var models
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    private var isNarrow: Bool { width == .compact }
    #else
    private let isNarrow = false
    #endif

    var body: some View {
        // Next to a wide button a phone leaves the text a few letters per line.
        let below = isNarrow && !models.isReady(model) && models.downloads[model.id] == nil
        let ready = models.isReady(model)
        let download = models.downloads[model.id]
        let warning = models.systemAvailability(model)

        HStack(alignment: .center, spacing: 14) {
            Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                .font(.title3.weight(.light))
                .foregroundStyle(isActive ? .primary : .tertiary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(model.name).font(.headline)
                    if model.isRecommended { Image(systemName: "star.fill").font(.caption2).foregroundStyle(Theme.amber) }
                }
                Text(model.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text([model.sizeLabel, "·", model.languages, model.minRAMGB > 0 ? loc("· \(model.minRAMGB)+ ГБ ОЗУ") : ""].filter { !$0.isEmpty }.joined(separator: " "))
                .font(.caption2.weight(.medium))
                .foregroundStyle(.tertiary)
                if let warning, ready {
                    Label(warning, systemImage: "exclamationmark.circle")
                        .font(.caption2)
                        .foregroundStyle(.primary)
                }
                if let download {
                    VStack(alignment: .leading, spacing: 3) {
                        ProgressView(value: download.fraction).tint(.primary)
                        Text(download.caption)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.top, 2)
                }
                if below { trailing(ready: ready, downloading: false, partial: models.partials[model.id]).padding(.top, 6) }
            }
            Spacer(minLength: 8)
            if !below { trailing(ready: ready, downloading: download != nil, partial: models.partials[model.id]) }
        }
        .glassCard(tint: isActive ? tint : nil, interactive: ready, padding: 14)
        .contentShape(.rect)
        .onTapGesture { if ready { onSelect() } }
        .contextMenu {
            if ready && !model.isBuiltIn {
                Button(role: .destructive, action: onDelete) { Label("Удалить", systemImage: "trash") }
            } else if models.partials[model.id] != nil {
                Button(role: .destructive) { models.discardDownload(model.id) } label: { Label("Удалить загруженное", systemImage: "trash") }
            }
        }
    }

    @ViewBuilder
    private func trailing(ready: Bool, downloading: Bool, partial: ModelManager.Partial?) -> some View {
        if downloading {
            Button { models.pauseDownload(model.id) } label: { Image(systemName: "pause").font(.caption) }
                .buttonStyle(RingButtonStyle(size: 30))
                .help("Приостановить")
                .accessibilityLabel("Приостановить загрузку")
        } else if !ready {
            Button { models.download(model) } label: { Text(partial.map { loc("Продолжить · \($0.percent) %") } ?? loc("Скачать · \(model.sizeLabel)")) }
                .buttonStyle(.bordered)
        } else if isActive {
            Text("Выбрана").eyebrow()
        } else {
            Text("Выбрать")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }

    private var icon: String {
        switch model.runtime {
        case .appleSpeech: "apple.logo"
        case .appleFoundation: "apple.intelligence"
        case .whisperKit, .tinyASR, .gigaAM: "waveform.circle"
        case .llamaCpp: "brain"
        case .diffusion: "paintbrush"
        }
    }
}

extension ModelManager.DownloadState {
    /// "120 МБ из 217 МБ", plus what is going on when bytes aren't flowing.
    var caption: String {
        let size = total > 0 ? loc("\(received.formattedBytes) из \(total.formattedBytes)") : loc("Подключаюсь…")
        return switch phase {
        case .downloading: size
        case .waiting: total > 0 ? loc("\(size) · нет связи, продолжу сам") : loc("Нет связи, продолжу сам")
        case .held: loc("Жду Wi‑Fi. Мобильную сеть можно разрешить в «Моделях»")
        case .verifying: loc("Проверяю файл…")
        }
    }
}
