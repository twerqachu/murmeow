import SwiftUI

extension AppModel {
    /// At the first launch, and again only when a recording needs a model nobody has agreed to.
    func offerWelcome() {
        guard !UserDefaults.standard.bool(forKey: Prefs.downloadsAgreed), !UserDefaults.standard.bool(forKey: WelcomeView.seen) else { return }
        showWelcome = true
    }
}

/// What Murmeow does and what it has to download for that. Nothing large is fetched before this is answered.
struct WelcomeView: View {
    static let seen = "welcome.seen"

    @Environment(AppModel.self) private var app
    @Environment(ModelManager.self) private var models
    @Environment(ProcessingCenter.self) private var processing
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Prefs.speechModel) private var speechID = ModelCatalog.defaultSpeechID
    @AppStorage(Prefs.languageModel) private var languageID = ModelCatalog.defaultLanguageID
    @AppStorage(Prefs.cellularDownloads) private var cellular = false

    private var needed: [ModelDescriptor] { [speechID, languageID].compactMap(models.descriptor).filter { !models.isReady($0) } }

    /// Everything the system brings along, when it speaks the language.
    private var canUseSystem: Bool {
        guard let ai = models.descriptor(ModelCatalog.appleIntelligenceID), models.systemAvailability(ai) == nil else { return false }
        return Prefs.usualLanguage == .en && ProcessingCenter.appleIntelligenceSupports("en")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PixelCat(whole: true).frame(width: 110)
                Text("Всё остаётся на устройстве").font(.title2.weight(.semibold))
                Text("Murmeow записывает голос, превращает его в текст и делает сводку без интернета. Для этого один раз нужно скачать модели.")
                    .foregroundStyle(.secondary)
                if !needed.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(needed) { m in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.kind == .speech ? "Голос в текст" : "Сводка и анализ").font(.headline)
                                    Text(m.name).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(m.sizeLabel).monospacedDigit()
                            }
                        }
                        Rectangle().fill(Theme.line).frame(height: 1)
                        Toggle("Скачивать по мобильной сети", isOn: $cellular).onChange(of: cellular) { models.networkRuleChanged() }
                    }
                    .glassCard()
                }
                VStack(alignment: .leading, spacing: 10) {
                    Button { agree(download: true) } label: { Label(needed.isEmpty ? "Начать" : "Скачать", systemImage: needed.isEmpty ? "checkmark" : "arrow.down") }
                        .buttonStyle(.ink).keyboardShortcut(.defaultAction)
                    if canUseSystem, !needed.isEmpty {
                        Button("Обойтись моделями Apple, без загрузки") {
                            (speechID, languageID) = (ModelCatalog.appleSpeechID, ModelCatalog.appleIntelligenceID)
                            agree(download: false)
                        }
                        .buttonStyle(.bordered)
                    }
                    if !needed.isEmpty { Button("Позже") { close() }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.top, 4) }
                }
                Text("Записывать можно и до загрузки. Другие модели — в «Настройках» → «Модели».").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(28)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.paper.ignoresSafeArea())
        #if os(macOS)
        .frame(width: 480, height: 600)
        #endif
    }

    private func agree(download: Bool) {
        UserDefaults.standard.set(true, forKey: Prefs.downloadsAgreed)
        if download { needed.forEach(models.download) }
        processing.consentGiven()
        close()
    }

    private func close() {
        UserDefaults.standard.set(true, forKey: Self.seen)
        dismiss()
    }
}
