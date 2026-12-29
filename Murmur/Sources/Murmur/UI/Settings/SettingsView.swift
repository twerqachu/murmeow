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
    @AppStorage(Prefs.feelsStages) private var feelsStages = true
    @AppStorage(Prefs.followUps) private var followUps = true
    @AppStorage(Prefs.autoPicture) private var autoPicture = true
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

    /// Chosen for Murmeow alone; the system keeps it under this name and reads it when the app starts.
    @State private var appLanguage = UILanguage.chosen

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
                NavigationLink { VaultSettings() } label: { Label("Закрытые заметки", systemImage: "lock") }
            }

            Section {
                NavigationLink { ModelsView() } label: {
                    Label("Модели", systemImage: "cpu")
                }
            } footer: {
                Text("Распознавание: \(models.descriptor(speechID)?.name ?? "—") · Анализ: \(models.descriptor(languageID)?.name ?? "—")")
            }

            Section {
                Picker(selection: $appLanguage) {
                    Text("Как в системе").tag("")
                    Text(verbatim: "Русский").tag("ru")
                    Text(verbatim: "English").tag("en")
                } label: {
                    Label("Язык приложения", systemImage: "character.book.closed")
                }
                .onChange(of: appLanguage) { UILanguage.chosen = appLanguage }
            } footer: {
                if appLanguage != UILanguage.atStart { Text("Закройте Murmeow и откройте снова: язык сменится везде, кроме виджетов.") }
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
                #if os(iOS)
                if UIDevice.current.userInterfaceIdiom == .phone {
                    Toggle(isOn: $feelsStages) { Label("Вибрация на каждом этапе", systemImage: "iphone.radiowaves.left.and.right") }
                }
                #endif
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
                Toggle(isOn: $autoPicture) { Label("Рисовать ко всем записям", systemImage: "photo") }
            } header: {
                Text("Картинки")
            } footer: {
                Text("Языковая модель придумывает сцену, модель рисования рисует её на устройстве. Записи без картинки получают её сами, по одной, пока приложение открыто. Модель рисования нужно один раз скачать.")
            }

            Section {
                Toggle(isOn: $followUps) { Label("Спрашивать о прошлых записях", systemImage: "text.bubble") }
                    .onChange(of: followUps) { app.thinkOver() }
            } footer: {
                Text("Если в старой записи осталось что-то недосказанное, на её странице появится вопрос. Все вопросы собраны на вкладке «О вас», не больше пяти сразу; о цельных записях Murmeow не спрашивает.")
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
                NavigationLink { StorageView() } label: { Label("Хранение", systemImage: "externaldrive") }
            } header: {
                Text("Записи")
            } footer: {
                Text(FolderSync.shared.folderName.map { loc("Синхронизация с папкой «\($0)»") } 
                    ?? FolderSync.server.account.map { loc("Синхронизация с сервером \($0.address.host() ?? "")") }
                    ?? FolderSync.drive.driveOwner.map { loc("Синхронизация с Google Диском, \($0)") }
                    ?? FolderSync.neon.base.map { loc("Синхронизация с базой Neon, \($0.name)") }
                    ?? loc("Общая папка или свой сервер для iPhone, iPad и Mac, копии библиотеки, файлы, которые не прочитались."))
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
                NavigationLink { LicensesView() } label: { Label("Лицензии", systemImage: "doc.text") }
            } header: {
                Text("О приложении")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background { AuroraBackground(tint: Theme.indigo) }
        #if os(iOS)
        .navigationTitle("Профиль и настройки")
        .navigationBarTitleDisplayMode(.inline)
        #else
        .navigationTitle("Настройки")
        #endif
    }
}

#if os(iOS)
/// At the top of every tab: who the user is, and the settings.
struct ProfileButton: View {
    var body: some View {
        NavigationLink { SettingsView() } label: { Image(systemName: "person") }
            .accessibilityLabel("Профиль и настройки")
    }
}
#endif
