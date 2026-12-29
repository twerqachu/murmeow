import SwiftUI

/// Browse any Hugging Face repo and pick a GGUF file or a WhisperKit model folder,
/// or paste a direct download URL.
struct AddModelSheet: View {
    @Environment(ModelManager.self) private var models
    @Environment(\.dismiss) private var dismiss
    @State private var repo = ""
    @State private var files: [HuggingFaceClient.RepoFile] = []
    @State private var whisperFolders: [(String, Int64)] = []
    @State private var loading = false
    @State private var error: String?
    @State private var directURL = ""

    private let suggestions = [
        "unsloth/Qwen3.5-0.8B-GGUF", "unsloth/Qwen3.5-2B-GGUF", "unsloth/gemma-3-1b-it-GGUF",
        "bartowski/SmolLM2-1.7B-Instruct-GGUF", "argmaxinc/whisperkit-coreml",
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("автор/репозиторий", text: $repo)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            #endif
                            .onSubmit { Task { await fetch() } }
                        if loading { ProgressView() } else {
                            Button("Найти") { Task { await fetch() } }.disabled(repo.isEmpty)
                        }
                    }
                } header: {
                    Text("Репозиторий Hugging Face")
                } footer: {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(suggestions, id: \.self) { s in
                                Button(s) { repo = s; Task { await fetch() } }
                                    .font(.caption)
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }

                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.primary) }
                }

                if !whisperFolders.isEmpty {
                    Section("Модели WhisperKit (распознавание речи)") {
                        ForEach(whisperFolders, id: \.0) { folder, bytes in
                            Button {
                                let m = models.addCustom(repo: repo, path: folder, runtime: .whisperKit, bytes: bytes, tokenizerRepo: tokenizer(for: folder))
                                models.download(m)
                                dismiss()
                            } label: {
                                row(name: folder, bytes: bytes, symbol: "waveform.circle")
                            }
                        }
                    }
                }

                if !files.isEmpty {
                    Section("Файлы GGUF (языковые модели)") {
                        ForEach(files) { f in
                            Button {
                                let m = models.addCustom(repo: repo, path: f.path, runtime: .llamaCpp, bytes: f.bytes)
                                models.download(m)
                                dismiss()
                            } label: {
                                row(name: f.path, bytes: f.bytes, symbol: "brain")
                            }
                        }
                    }
                }

                Section {
                    TextField("https://…/model.gguf", text: $directURL)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    Button("Скачать по ссылке") {
                        if let url = URL(string: directURL), url.scheme?.hasPrefix("http") == true {
                            models.download(models.addCustom(url: url))
                            dismiss()
                        }
                    }
                    .disabled(URL(string: directURL)?.pathExtension.lowercased() != "gguf")
                } header: {
                    Text("Прямая ссылка на .gguf")
                } footer: {
                    Text("Небольшие модели (0.5–2B, квантизация Q4/Q8) работают на iPhone быстрее всего.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Добавить модель")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
    }

    private func row(name: String, bytes: Int64, symbol: String) -> some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(Theme.violet)
            Text(name).font(.callout).lineLimit(2).foregroundStyle(.primary)
            Spacer()
            Text(bytes.formattedBytes).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.violet)
        }
    }

    private func fetch() async {
        let r = repo.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "https://huggingface.co/", with: "")
        repo = r
        loading = true
        error = nil
        files = []
        whisperFolders = []
        defer { loading = false }
        do {
            let all = try await HuggingFaceClient().listFiles(repo: r)
            files = all.filter { $0.path.lowercased().hasSuffix(".gguf") && !$0.path.contains("mmproj") }
                .sorted { $0.bytes < $1.bytes }
            // A WhisperKit model folder contains AudioEncoder.mlmodelc.
            var folders: [String: Int64] = [:]
            for f in all {
                let comps = f.path.split(separator: "/")
                if let idx = comps.firstIndex(where: { $0 == "AudioEncoder.mlmodelc" }), idx > 0 {
                    folders[comps[0..<idx].joined(separator: "/"), default: 0] += 0
                }
            }
            for key in folders.keys {
                folders[key] = all.filter { $0.path.hasPrefix(key + "/") }.reduce(0) { $0 + $1.bytes }
            }
            whisperFolders = folders.map { ($0.key, $0.value) }.sorted { $0.1 < $1.1 }
            if files.isEmpty && whisperFolders.isEmpty { error = HuggingFaceClient.HFError.notFound.localizedDescription }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func tokenizer(for folder: String) -> String {
        let f = folder.lowercased()
        if f.contains("large-v3") { return "openai/whisper-large-v3" }
        if f.contains("large-v2") { return "openai/whisper-large-v2" }
        for size in ["tiny", "base", "small", "medium"] where f.contains(size) {
            return "openai/whisper-\(size)" + (f.contains(".en") ? ".en" : "")
        }
        return "openai/whisper-large-v3"
    }
}
