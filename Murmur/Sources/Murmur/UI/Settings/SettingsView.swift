import SwiftUI

struct SettingsView: View {
    @Environment(ModelManager.self) private var models
    @Environment(AppModel.self) private var app
    @AppStorage(Prefs.language) private var language = SpeechLanguage.ru.rawValue
    @AppStorage(Prefs.autoTranscribe) private var autoTranscribe = true
    @AppStorage(Prefs.autoAnalyze) private var autoAnalyze = true
    @AppStorage(Prefs.summaryLanguage) private var summaryLanguage = "ru"
    @AppStorage(Prefs.perspectivePrefix + "psychologist") private var psych = true
    @AppStorage(Prefs.perspectivePrefix + "doctor") private var doctor = true
    @AppStorage(Prefs.perspectivePrefix + "interlocutor") private var interlocutor = true
    @AppStorage(Prefs.followUps) private var followUps = true
    @AppStorage(Prefs.autoPicture) private var autoPicture = false
    @AppStorage(Prefs.pictureStyle) private var pictureStyle = PictureStyle.squares.rawValue
    @AppStorage(Prefs.speechModel) private var speechID = ModelCatalog.defaultSpeechID
    @AppStorage(Prefs.languageModel) private var languageID = ModelCatalog.defaultLanguageID
    @Environment(\.openURL) private var openURL
    @State private var hfToken = Keychain.read("hf_token") ?? ""

    private var reminderTime: Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: app.reminders.minutes / 60, minute: app.reminders.minutes % 60, second: 0, of: .now) ?? .now },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); app.reminders.minutes = (c.hour ?? 9) * 60 + (c.minute ?? 0) })
    }

    private func openNotificationSettings() {
        #if os(iOS)
        let link = UIApplication.openNotificationSettingsURLString
        #else
        let link = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        #endif
        if let url = URL(string: link) { openURL(url) }
    }

    var body: some View {
        @Bindable var blocks = Blocks.shared
        @Bindable var reminders = app.reminders
        Form {
            Section {
                Button { app.showProfile = true } label: {
                    HStack {
                        Label("О вас", systemImage: "person")
                        Spacer()
                        Text(ProfileStore.shared.profile.isEmpty ? loc("Познакомиться") : ProfileStore.shared.profile.name).foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            } footer: {
                Text("Несколько вопросов о вас. Ответы помогают точнее разбирать записи.")
            }

            Section {
                NavigationLink { ModelsView() } label: {
                    Label("Модели", systemImage: "cpu")
                }
            } footer: {
                Text("Распознавание: \(models.descriptor(speechID)?.name ?? "—") · Анализ: \(models.descriptor(languageID)?.name ?? "—")")
            }

            Section {
                Picker(selection: $language) {
                    ForEach(SpeechLanguage.allCases) { Text($0.label).tag($0.rawValue) }
                } label: {
                    Label("Язык речи", systemImage: "globe")
                }
                Toggle(isOn: $autoTranscribe) { Label("Расшифровывать сразу", systemImage: "text.bubble") }
                Toggle(isOn: $autoAnalyze) { Label("Делать сводку и анализ", systemImage: "sparkles") }
                    .disabled(!autoTranscribe)
            } header: {
                Text("Обработка")
            }

            Section {
                Picker(selection: $summaryLanguage) {
                    Text("Как в записи").tag("same")
                    Text("Русский").tag("ru")
                    Text("Английский").tag("en")
                } label: {
                    Label("Язык сводки", systemImage: "character.bubble")
                }
                Toggle(isOn: $psych) { Label("Психолог", systemImage: "brain.head.profile") }
                Toggle(isOn: $doctor) { Label("Доктор", systemImage: "stethoscope") }
                Toggle(isOn: $interlocutor) { Label("Собеседник", systemImage: "bubble.left.and.text.bubble.right") }
            } header: {
                Text("Анализ")
            } footer: {
                Text("Каждый взгляд — отдельный абзац в анализе записи. Отключите лишние, чтобы маленькая модель работала быстрее.")
            }

            Section {
                Picker(selection: $pictureStyle) {
                    ForEach(PictureStyle.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    Label("Стиль", systemImage: "paintbrush")
                }
                Toggle(isOn: $autoPicture) { Label("Рисовать сразу после анализа", systemImage: "photo") }
            } header: {
                Text("Картинки")
            } footer: {
                Text("Языковая модель придумывает сцену, модель рисования рисует её на устройстве. Сразу после анализа — только если модель рисования уже скачана.")
            }

            Section {
                Toggle(isOn: $followUps) { Label("Спрашивать о прошлых записях", systemImage: "text.bubble") }
                    .onChange(of: followUps) { app.thinkOver() }
            } footer: {
                Text("Если в старой записи осталось что-то недосказанное, на её странице появится вопрос. Все вопросы собраны в поиске, не больше пяти сразу; о цельных записях Murmeow не спрашивает.")
            }

            Section {
                Toggle(isOn: $blocks.questions) { Label("Вопросы", systemImage: "questionmark.bubble") }
                Toggle(isOn: $blocks.tasks) { Label("Дела", systemImage: "checklist") }
            } header: {
                Text("Показывать")
            } footer: {
                Text("Вопросы — «Всё ли так?», «Чей это голос?» и опрос. Дела — задачи, фоллоуапы и обещания. Пока выключено, их нет нигде. Собранное не удаляется.")
            }

            Section {
                Toggle(isOn: $reminders.isOn) { Label("Спрашивать, о чём напомнить", systemImage: "bell") }
                DatePicker(selection: reminderTime, displayedComponents: .hourAndMinute) { Label("Обычное время", systemImage: "clock") }
                NavigationLink { RemindersView() } label: { Label("Запланированные", systemImage: "list.bullet").badge(ReminderStore.shared.upcoming().count) }
                if reminders.isDenied {
                    Button { openNotificationSettings() } label: { Label("Разрешить уведомления в системе", systemImage: "bell.slash") }
                }
            } header: {
                Text("Напоминания")
            } footer: {
                Text("Когда в записи есть дело со сроком, Murmeow спросит, правильно ли понял. Без вашего «да» напоминание не создаётся.")
            }

            Section {
                NavigationLink { StyleSettingsView() } label: {
                    Label("Внешний вид", systemImage: "paintbrush.pointed")
                }
                NavigationLink { CorrectionsView() } label: {
                    Label("Работа над ошибками", systemImage: "pencil.and.list.clipboard")
                }
                NavigationLink { FeedbackSettingsView() } label: {
                    Label("Данные для обучения", systemImage: "point.3.connected.trianglepath.dotted")
                }
            } header: {
                Text("Персонализация")
            }

            Section {
                NavigationLink {
                    SyncView()
                } label: {
                    Label("Облачные хранилища", systemImage: "icloud.and.arrow.up")
                        .badge("Скоро")
                }
            } header: {
                Text("Синхронизация")
            }

            Section {
                SecureField("hf_…", text: $hfToken)
                    .onSubmit { Keychain.save(hfToken, for: "hf_token") }
                    .onChange(of: hfToken) { _, v in Keychain.save(v, for: "hf_token") }
            } header: {
                Text("Токен Hugging Face")
            } footer: {
                Text("Нужен только для закрытых моделей. Хранится в Связке ключей.")
            }

            Section {
                LabeledContent("Версия", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                Link(destination: URL(string: "https://huggingface.co/models?library=gguf")!) {
                    Label("Каталог моделей GGUF", systemImage: "arrow.up.right.square")
                }
            } header: {
                Text("О приложении")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background { AuroraBackground(tint: Theme.indigo) }
        .navigationTitle("Настройки")
    }
}

struct SyncView: View {
    @State private var alert: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Скоро").eyebrow()
                    Text("Синхронизация").font(.system(size: 30, weight: .semibold))
                    Text("Скоро записи, тексты и сводки в Markdown можно будет автоматически складывать в облако. Каждая запись — отдельная папка с аудио, транскриптом и сводкой.")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)

                ForEach(SyncCatalog.providers) { p in
                    Button {
                        Task {
                            do { try await p.connect() } catch { alert = error.localizedDescription }
                        }
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: p.symbol)
                                .font(.body.weight(.light))
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(.headline).foregroundStyle(.primary)
                                Text(p.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("скоро").eyebrow()
                        }
                        .glassCard(interactive: true, padding: 14)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(28)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background { AuroraBackground(tint: Theme.indigo) }
        .navigationTitle("Облака")
        .alert("Скоро", isPresented: .init(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("OK") {}
        } message: {
            Text(alert ?? "")
        }
    }
}
