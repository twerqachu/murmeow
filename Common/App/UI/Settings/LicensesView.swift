import SwiftUI

/// Who made the parts Murmeow stands on, and the rules they pass on to whoever uses them.
struct LicensesView: View {
    private struct Part: Identifiable {
        var name: String, by: String, license: String, link: String
        var id: String { name }
    }

    private static let parts = [
        Part(name: "DreamShaper 8 LCM", by: "Lykon", license: "CreativeML OpenRAIL-M", link: "https://huggingface.co/spaces/CompVis/stable-diffusion-license"),
        Part(name: "Gemma 3", by: "Google", license: "Gemma Terms of Use", link: "https://ai.google.dev/gemma/terms"),
        Part(name: "Llama 3.2", by: "Meta", license: "Llama 3.2 Community License · Built with Llama", link: "https://www.llama.com/llama3_2/license/"),
        Part(name: "Qwen 3 · Qwen 3.5", by: "Alibaba Cloud", license: "Apache 2.0", link: "https://huggingface.co/Qwen"),
        Part(name: "GigaAM v4", by: "Sber", license: "MIT", link: "https://huggingface.co/ai-sage/GigaAM-v4"),
        Part(name: "TinyASR", by: "Telegram", license: "Apache 2.0", link: "https://huggingface.co/TelegramMessenger/TinyASR"),
        Part(name: "Silero VAD", by: "Silero Team", license: "MIT", link: "https://github.com/snakers4/silero-vad"),
        Part(name: "Whisper", by: "OpenAI", license: "MIT", link: "https://github.com/openai/whisper"),
        Part(name: "WhisperKit", by: "Argmax", license: "MIT", link: "https://github.com/argmaxinc/WhisperKit"),
        Part(name: "speakerkit-coreml", by: "pyannote · Argmax", license: "CC BY 4.0", link: "https://huggingface.co/argmaxinc/speakerkit-coreml"),
        Part(name: "rubert-tiny2", by: "cointegrated", license: "MIT", link: "https://huggingface.co/cointegrated/rubert-tiny2"),
        Part(name: "llama.cpp", by: "ggml-org", license: "MIT", link: "https://github.com/ggml-org/llama.cpp"),
    ]

    var body: some View {
        Form {
            Section {
                Text("Картинки рисует модель с лицензией CreativeML OpenRAIL-M. Пользуясь ею, вы соглашаетесь не применять её, чтобы:")
                ForEach(rules, id: \.self) { Text("• " + $0) }
                Link("Полный текст ограничений (приложение A)", destination: URL(string: Self.parts[0].link)!)
            } header: {
                Text("Правила для рисования")
            } footer: {
                Text("Это краткий пересказ. Действует полный текст лицензии.")
            }
            Section {
                ForEach(Self.parts) { p in
                    Link(destination: URL(string: p.link)!) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).foregroundStyle(.primary)
                            Text(verbatim: "\(p.by) · \(p.license)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Модели и библиотеки")
            } footer: {
                Text("Gemma и Llama скачиваются, только если вы их выберете, и у них есть свои правила использования.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background { AuroraBackground(tint: Theme.indigo) }
        .navigationTitle("Лицензии")
    }

    private var rules: [String] {
        [loc("нарушать законы"), loc("причинять вред детям"), loc("вредить людям ложной информацией"), loc("раскрывать личные данные во вред человеку"),
         loc("унижать, преследовать или травить людей"), loc("принимать автоматические решения, которые ущемляют чьи-то права"),
         loc("дискриминировать людей по поведению или признакам"), loc("пользоваться уязвимостью людей им во вред"),
         loc("давать медицинские советы или толковать анализы"), loc("обслуживать правосудие, полицию и миграционный контроль")]
    }
}
