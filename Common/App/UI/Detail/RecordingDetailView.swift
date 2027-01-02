import SwiftUI

enum DetailTab: String, CaseIterable, Identifiable {
    case summary, insights, transcript
    var id: String { rawValue }
    var title: String {
        switch self {
        case .summary: loc("Сводка")
        case .insights: loc("Анализ")
        case .transcript: loc("Текст")
        }
    }
}

struct RecordingDetailView: View {
    @Bindable var recording: Recording
    /// The first page of a sheet is closed, not left.
    var isRoot = false
    @Environment(AppModel.self) private var app
    @Environment(AudioPlayer.self) private var player
    @Environment(ProcessingCenter.self) private var processing
    @Environment(\.dismiss) private var dismiss
    @State private var tab: DetailTab = .summary
    /// The text is being corrected.
    @State private var editing = false
    /// The tabs have gone under the bar.
    @State private var tabsAbove = false
    @State private var showRetranscribe = false
    @State private var showMarkdown = false
    /// A name or date tapped in the text.
    @State private var opened: EntityRef?
    /// Tapped in the Markdown sheet: opens once the sheet is gone.
    @State private var afterSheet: EntityRef?
    /// A notebook it lies in, tapped.
    @State private var shelf: NotebookRef?
    @State private var renaming = false
    @State private var rewriting = false
    @State private var newTitle = ""
    @State private var confirmDelete = false

    /// Very few words for a long recording usually means the wrong language was used.
    static func looksMisrecognized(_ t: Transcript, duration: Double) -> Bool {
        guard duration > 30, !t.isEdited else { return false }
        let wordsPerMinute = Double(t.wordCount) / (duration / 60)
        return wordsPerMinute < 25
    }

    private var tabs: [DetailTab] { DetailTab.allCases.filter { $0 != .transcript || !StyleStore.shared.isHidden(.transcript) } }

    private var tint: Color { recording.analysis.map { Theme.sentimentColor($0.sentiment.score) } ?? Theme.violet }

    var body: some View {
        ScrollViewReader { scroll in
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hero
                if let stage = processing.stage(for: recording.id) {
                    ProcessingCard(stage: stage, tint: tint)
                } else if processing.needsLanguageModel.contains(recording.id) {
                    NeedsModelCard(recording: recording)
                } else if let error = processing.errors[recording.id] {
                    ErrorCard(message: error) { processing.enqueue(recording, recording.transcript == nil ? .full : .analyze) }
                }
                if processing.stage(for: recording.id) == nil, let t = recording.transcript, Self.looksMisrecognized(t, duration: recording.duration) {
                    MisrecognizedCard(recording: recording, transcript: t) { showRetranscribe = true }
                }
                if Blocks.shared.questions, recording.speaker == nil, app.unknownVoices.contains(recording.id) { SpeakerPicker(recording: recording).glassCard() }
                ReminderInvitation(recording: recording.id)
                ForEach(ReminderStore.shared.upcoming(for: recording.id)) { ReminderRow(reminder: $0) }
                WordTabs(items: tabs, selection: $tab, title: \.title)
                    .id("tabs")
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY < 0 } action: { tabsAbove = $0 }

                TabSwipe(items: tabs, selection: $tab, isLocked: editing) {
                    switch tab {
                    case .summary:
                        SummarySection(recording: recording, tint: tint, rewrite: { rewriting = true }) {
                            if !StyleStore.shared.isHidden(.picture), recording.transcript != nil { PictureSection(recording: recording) }
                            BranchSection(recording: recording)
                            NotebookShelf(recording: recording) { shelf = $0 }
                        }
                    case .insights: InsightsSection(recording: recording)
                    case .transcript: TranscriptSection(recording: recording, tint: tint, showRetranscribe: $showRetranscribe, editing: $editing)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 120)
            .pageColumn()
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        // Another tab is read from its beginning.
        .onChange(of: tab) {
            editing = false
            if tabsAbove { scroll.scrollTo("tabs", anchor: .top) }
        }
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .background { AuroraBackground(tint: tint) }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                MiniPlayer(page: recording.id)
                if recording.hasAudio {
                    PlayerBar(recording: recording, tint: tint)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 6)
                }
            }
        }
        .pageBar(recording.shownTitle, isRoot: isRoot) {
            favoriteButton
            shareMenu
            moreMenu
        }
        #if os(macOS)
        // Only the Mac has a menu bar.
        .focusedSceneValue(\.recordingActions, RecordingActions(
            id: recording.id,
            togglePlay: { if recording.hasAudio { player.toggle(recording.audioURL) } },
            retranscribe: { showRetranscribe = true },
            reanalyze: { processing.enqueue(recording, .analyze) },
            showMarkdown: { showMarkdown = true },
            delete: { confirmDelete = true }))
        #endif
        .onAppear {
            app.shownRecordings.append(recording.id)
            if recording.hasAudio { player.prepare(recording.audioURL) }
        }
        // The recording itself plays on, see `MiniPlayer`.
        .onDisappear {
            if let i = app.shownRecordings.lastIndex(of: recording.id) { app.shownRecordings.remove(at: i) }
            player.stopClip()
        }
        .sheet(isPresented: $showRetranscribe) { RetranscribeSheet(recording: recording) }
        .linksNames(of: recording) { opened = $0 }
        #if DEBUG && os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .openName)) { opened = $0.object as? EntityRef }
        #endif
        .navigationDestination(item: $opened) { EntityPage(ref: $0) }
        .navigationDestination(item: $shelf) { NotebookView(ref: $0) }
        .sheet(isPresented: $showMarkdown, onDismiss: { opened = afterSheet ?? opened; afterSheet = nil }) {
            MarkdownPreviewSheet(recording: recording) { afterSheet = $0; showMarkdown = false }
        }
        .sheet(isPresented: $rewriting) { SummaryEditSheet(recording: recording) }
        .alert("Название", isPresented: $renaming) {
            TextField("Название", text: $newTitle)
            Button("Сохранить") {
                let t = newTitle.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { recording.title = t; recording.hasCustomTitle = true }
            }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить запись навсегда?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                dismiss()
                app.delete(recording)
            }
        } message: {
            Text("Аудио, текст и анализ будут удалены.")
        }
    }

    // MARK: Hero

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            RecordingFacts(recording: recording)
            if let speaker = recording.speaker, recording.source != .typed {
                Button { app.askingSpeaker = recording } label: {
                    HStack(spacing: 5) {
                        Image(systemName: speaker == .several ? "person.2" : "person").imageScale(.small)
                        Text((speaker == .me ? loc("Мой голос") : speaker.label) + (VoiceStore.shared.isGuessed(recording.id) ? loc(" · узнал сам") : ""))
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Изменить, чей это голос")
            }
            // Otherwise it stands in its branch below.
            if let q = recording.replyTo, app.recording(q.recordingID) == nil {
                Text("Ответ на «\(QuestionTranslations.shared.shown(q))»").font(.subheadline).foregroundStyle(.secondary)
            }
            Text(recording.shownTitle)
                .pageTitle()
                .onTapGesture { newTitle = recording.title; renaming = true }
            if let tldr = recording.analysis?.tldr, !tldr.isEmpty {
                LinkedText(tldr)
                    .font(.reading)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 12)
    }

    // MARK: Toolbar

    private var favoriteButton: some View {
        Button(action: star) { Image(systemName: "star").symbolVariant(recording.isFavorite ? .fill : .none) }
            .sensoryFeedback(.selection, trigger: recording.isFavorite)
            .accessibilityLabel(recording.isFavorite ? "Убрать из избранного" : "В избранное")
            .hotkey(.s, star)
    }

    private func star() {
        recording.isFavorite.toggle()
        PixelStage.shared.show(recording.isFavorite ? .star : .unstar)
    }

    private var shareMenu: some View {
        Menu {
            ShareLink(items: MarkdownExporter.exportFiles(for: recording, audio: false, markdown: true, transcript: false)) {
                Label("Сводка в Markdown", systemImage: "doc.richtext")
            }
            ShareLink(items: MarkdownExporter.exportFiles(for: recording, audio: false, markdown: false, transcript: true)) {
                Label("Транскрипт (.txt)", systemImage: "doc.plaintext")
            }
            ShareLink(items: MarkdownExporter.exportFiles(for: recording, audio: true, markdown: false, transcript: false)) {
                Label("Аудио (.m4a)", systemImage: "waveform")
            }
            ShareLink(items: MarkdownExporter.exportFiles(for: recording, audio: true, markdown: true, transcript: true)) {
                Label("Всё вместе", systemImage: "square.stack.3d.up")
            }
            Divider()
            Button { copyToClipboard(MarkdownExporter.markdown(for: recording)) } label: {
                Label("Скопировать Markdown", systemImage: "doc.on.doc")
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .accessibilityLabel("Поделиться")
    }

    private var moreMenu: some View {
        Menu {
            Button { showRetranscribe = true } label: { Label("Распознать заново…", systemImage: "waveform.badge.magnifyingglass") }
                .disabled(!recording.hasAudio)
            Button { PixelStage.shared.show(.spark); processing.enqueue(recording, .analyze) } label: { Label("Пересоздать анализ", systemImage: "sparkles") }
                .disabled(recording.transcript == nil)
            Button { showMarkdown = true } label: { Label("Просмотр Markdown", systemImage: "text.document") }
            Button { newTitle = recording.title; renaming = true } label: { Label("Переименовать", systemImage: "pencil") }
            Button { rewriting = true } label: { Label("Исправить содержание", systemImage: "text.badge.checkmark") }
                .disabled(recording.analysis == nil)
            Divider()
            Button(role: .destructive) { confirmDelete = true } label: { Label("Удалить", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("Ещё")
    }
}

func copyToClipboard(_ text: String) {
    #if os(iOS)
    UIPasteboard.general.string = text
    #else
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #endif
}

struct ProcessingCard: View {
    var stage: ProcessingCenter.Stage
    var tint: Color

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                ProgressRing(progress: stage.fraction)
                PixelCat().frame(width: 21)
            }
            .frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 3) {
                ShimmerText(text: stage.label).font(.headline)
            }
            Spacer()
        }
        .glassCard(tint: tint)
    }

    private var isAnalyzing: Bool {
        if case .analyzing = stage { return true }
        return false
    }
}

struct MisrecognizedCard: View {
    var recording: Recording
    var transcript: Transcript
    var chooseOther: () -> Void
    @Environment(ProcessingCenter.self) private var processing

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Theme.amber)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Похоже, речь распознана неверно").font(.headline)
                    Text("Всего \(transcript.wordCount) слов за \(TimeFormat.short(recording.duration)) (язык: \(SpeechLanguage.display(transcript.language))). Обычно так бывает, когда выбран не тот язык.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                if let language = Prefs.usualLanguage {
                    Button {
                        processing.enqueue(recording, .transcribe(modelID: nil, language: language))
                        processing.enqueue(recording, .analyze)
                    } label: {
                        Label(language == .ru ? "Распознать на русском" : "Распознать на английском", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.ink)
                    .tint(Theme.violet)
                }
                Button("Другой язык или модель…", action: chooseOther)
                    .buttonStyle(.bordered)
            }
        }
        .glassCard(tint: Theme.amber)
    }
}

struct NeedsModelCard: View {
    var recording: Recording
    @Environment(ProcessingCenter.self) private var processing
    @Environment(ModelManager.self) private var models

    var body: some View {
        let download = models.downloads[ModelCatalog.defaultLanguageID]
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "brain.head.profile")
                    .foregroundStyle(Theme.violet)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Нужна языковая модель").font(.headline)
                    Text(ProcessingCenter.noModelMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if let download {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: download.fraction).tint(Theme.violet)
                    Text("Скачиваю Qwen 3.5 · \(download.caption). Анализ запустится сам.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button {
                    processing.installRecommendedLanguageModel(thenAnalyze: recording)
                } label: {
                    Label(models.partials[ModelCatalog.defaultLanguageID].map { loc("Продолжить загрузку · \($0.percent) %") } ?? loc("Скачать Qwen 3.5 · 2B (1,3 ГБ)"), systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.ink)
                .tint(Theme.violet)
            }
        }
        .glassCard(tint: Theme.violet)
    }
}

struct ErrorCard: View {
    var message: String
    var retry: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
            Text(message).font(.subheadline)
            Spacer()
            Button("Повторить", action: retry).buttonStyle(.bordered)
        }
        .glassCard(tint: .orange)
    }
}
