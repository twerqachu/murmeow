import SwiftUI

struct RecorderView: View {
    @Environment(AppModel.self) private var app
    @Environment(AudioRecorder.self) private var recorder
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage(Prefs.language) private var languageRaw = SpeechLanguage.ru.rawValue
    @Namespace private var glassNS
    @State private var confirmDiscard = false
    @State private var error: String?
    @State private var importing = false
    /// It was recording when the files were opened, and goes on if none is chosen.
    @State private var resumes = false

    private var language: SpeechLanguage { SpeechLanguage(rawValue: languageRaw) ?? .ru }
    private var isActive: Bool { recorder.state != .idle }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Spacer()
            if let question = app.voiceReply.map(QuestionTranslations.shared.shown) {
                Text(question)
                    .font(.title3.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 28)
            }
            // It listens, and moves its mouth along with the voice.
            PixelCat(whole: true, asleep: recorder.state == .paused, voice: recorder.state == .recording ? Double(recorder.level) : nil)
                .frame(width: 110)
                .padding(.bottom, 30)
            timer
            if recorder.isClosed || recorder.interrupted {
                Text(recorder.isClosed ? loc("Система остановила запись. Всё, что сказано, сохранено") : loc("Запись прервана. Нажмите на микрофон, чтобы продолжить"))
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 12)
            }
            LiveWaveform(levels: recorder.levels, active: recorder.state == .recording)
                .frame(height: 120)
                .padding(.vertical, 36)
            markersRow
            Spacer()
            controls
            if canImport { importButton.padding(.top, 26) }
            Color.clear.frame(height: canImport ? 20 : 34)
        }
        .padding(.horizontal, 28)
        .background(Theme.paper.ignoresSafeArea())
        .task {
            if recorder.state == .idle { await start() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: AudioImporter.types, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls) where !urls.isEmpty: takeFiles(urls)
            case .success: goOn()
            case .failure(let error): app.toast = error.localizedDescription; goOn()
            }
        } onCancellation: {
            goOn()
        }
        .confirmationDialog("Удалить запись?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                recorder.cancel()
                dismiss()
            }
            Button("Продолжить запись", role: .cancel) {}
        }
        .alert("Нет доступа к микрофону", isPresented: .constant(recorder.permissionDenied)) {
            #if os(iOS)
            Button("Открыть Настройки") {
                recorder.permissionDenied = false; dismiss()
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button("Не сейчас", role: .cancel) { recorder.permissionDenied = false; dismiss() }
            #else
            Button("OK") { recorder.permissionDenied = false; dismiss() }
            #endif
        } message: {
            Text("Разрешите доступ к микрофону в Настройках, чтобы записывать заметки.")
        }
    }

    // MARK: Parts

    private var topBar: some View {
        HStack {
            Button {
                if recorder.elapsed > 5 { confirmDiscard = true } else { recorder.cancel(); dismiss() }
            } label: {
                Image(systemName: "xmark").font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(RingButtonStyle(size: 36))
            .keyboardShortcut(.cancelAction)
            .keyHint("esc")

            Spacer()

            Menu {
                Picker("Язык", selection: $languageRaw) {
                    ForEach(SpeechLanguage.allCases) { l in
                        Text(l.label).tag(l.rawValue)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(language == .auto ? loc("Автоопределение") : language.label)
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.subheadline)
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .fixedSize()

            Spacer()

            // Balances the leading button so the language stays centred.
            Color.clear.frame(width: 36, height: 1)
        }
        .padding(.top, 16)
    }

    private var timer: some View {
        VStack(spacing: 14) {
            Text(recorder.state == .paused ? loc(.init("recorder.paused", defaultValue: "Пауза")) : recorder.state == .recording ? loc(.init("recorder.recording", defaultValue: "Запись")) : loc(.init("recorder.ready", defaultValue: "Готово")))
                .eyebrow()
                .contentTransition(.opacity)
            PixelDigits(text: TimeFormat.precise(recorder.elapsed), cell: 8)
        }
        .animation(Theme.motion, value: recorder.state)
    }

    private var markersRow: some View {
        HStack(spacing: 8) {
            if recorder.markers.isEmpty {
                Text("Отмечайте важные моменты флажком")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(Array(recorder.markers.suffix(5).enumerated()), id: \.offset) { _, m in
                    Chip(text: TimeFormat.short(m), symbol: "flag")
                        .transition(.opacity)
                }
            }
        }
        .frame(height: 30)
        .animation(Theme.motion, value: recorder.markers.count)
    }

    private var controls: some View {
        HStack(spacing: 28) {
            Button {
                recorder.addMarker()
            } label: {
                Image(systemName: "flag").font(.system(size: 17))
            }
            .buttonStyle(RingButtonStyle(size: 56))
            .hotkey(.m) { recorder.addMarker() }
            .opacity(isActive ? 1 : 0)
            .disabled(!isActive)
            .sensoryFeedback(.impact(weight: .light), trigger: recorder.markers.count)
            .help("Отметить момент")

            Button(action: pressMain) {
                Image(systemName: recorder.state == .recording ? "pause.fill" : "mic.fill")
                    .font(.system(size: 26, weight: .regular))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(RingButtonStyle(size: 84, filled: true))
            .hotkey(.r, pressMain)
            .overlay {
                Circle()
                    .strokeBorder(Theme.ink.opacity(0.25), lineWidth: 1)
                    .scaleEffect(1 + CGFloat(recorder.state == .recording ? recorder.level : 0) * 0.35 + 0.12)
                    .animation(.easeOut(duration: 0.12), value: recorder.level)
                    .allowsHitTesting(false)
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: recorder.state)

            Button {
                finish()
            } label: {
                Image(systemName: "checkmark").font(.system(size: 17, weight: .medium))
            }
            .buttonStyle(RingButtonStyle(size: 56))
            .keyHint("⏎")
            .opacity(isActive ? 1 : 0)
            .disabled(!isActive)
            .keyboardShortcut(.return, modifiers: [])
            .help("Сохранить")
        }
        .animation(Theme.motion, value: isActive)
    }

    private func pressMain() {
        switch recorder.state {
        case .idle: Task { await start() }
        case .recording: recorder.pause()
        case .paused: if recorder.isClosed { finish() } else { recorder.resume() }
        }
    }

    /// An answer and a story for a notebook are told, not brought in: a file would not get to where it belongs.
    private var canImport: Bool { app.voiceReply == nil && NotebookStore.shared.recordingInto == nil }

    private var importButton: some View {
        Button {
            resumes = recorder.state == .recording
            if resumes { recorder.pause() }
            importing = true
        } label: {
            Label("Импортировать запись", systemImage: "square.and.arrow.down")
        }
        .buttonStyle(.bordered)
    }

    // MARK: Actions

    private func goOn() {
        if resumes { recorder.resume() }
        resumes = false
    }

    /// The recording starts by itself, so its first seconds are nothing; what is longer was said on purpose and is kept.
    private func takeFiles(_ urls: [URL]) {
        if recorder.elapsed > 5 { finish() } else { recorder.cancel(); dismiss() }
        Task { await app.importFiles(urls) }
    }

    private func start() async {
        do {
            try await recorder.start(Draft(language: language.rawValue, reply: app.voiceReply, notebook: app.voiceReply == nil ? NotebookStore.shared.recordingInto : nil))
        } catch {
            app.toast = error.localizedDescription
            dismiss()
        }
    }

    private func finish() {
        guard var result = recorder.stop() else { dismiss(); return }
        // It can be changed while recording.
        result.language = language.rawValue
        if result.duration < 0.8 {
            result.delete()
            app.toast = loc("Слишком короткая запись")
        } else {
            app.saveRecording(result)
        }
        dismiss()
    }
}
