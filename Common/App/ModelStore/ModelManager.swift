import Foundation
import Network
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

@MainActor
@Observable
final class ModelManager {
    struct Installed: Codable, Hashable {
        var id: String
        var relativePath: String
        var bytes: Int64
        var installedAt: Date
    }

    struct DownloadState: Hashable {
        var received: Int64 = 0
        var total: Int64 = 0
        var currentFile = ""
        var phase = ChunkedDownloader.Phase.downloading
        var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }
    }

    /// An unfinished download whose bytes are still on disk.
    struct Partial: Codable, Hashable {
        var received: Int64
        var total: Int64
        /// Stopped by the user or by an error a retry can't fix; doesn't continue by itself.
        var paused: Bool
        var percent: Int { total > 0 ? Int(min(1, Double(received) / Double(total)) * 100) : 0 }
    }

    private struct Registry: Codable {
        var installed: [String: Installed] = [:]
        var custom: [ModelDescriptor] = []
        /// Optional so registries written by older versions still decode.
        var partials: [String: Partial]?
    }

    private(set) var installed: [String: Installed] = [:]
    private(set) var custom: [ModelDescriptor] = []
    private(set) var downloads: [String: DownloadState] = [:]
    private(set) var partials: [String: Partial] = [:]
    var lastError: String?

    private var downloadTasks: [String: Task<Void, Never>] = [:]
    /// Identifies the current run of each download, so a cancelled one can't touch its state.
    private var runs: [String: UUID] = [:]
    private var lastRemembered = Date.distantPast
    private var registryURL: URL { FileStore.modelsDir.appending(path: "registry.json") }

    /// The network costs money or is limited, and the user has not allowed it for models.
    private(set) var isHeld = false
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var isExpensive = false

    private func checkNetwork() { isHeld = isExpensive && !UserDefaults.standard.bool(forKey: Prefs.cellularDownloads) }

    /// The setting has changed: connections already open still go by the old one.
    func networkRuleChanged() {
        checkNetwork()
        for id in downloads.keys { if let m = descriptor(id) { pauseDownload(id); download(m) } }
    }

    init() {
        load()
        monitor.pathUpdateHandler = { [weak self] path in
            let expensive = path.isExpensive
            Task { @MainActor in self?.isExpensive = expensive; self?.checkNetwork() }
        }
        monitor.start(queue: DispatchQueue(label: "murmur.network"))
        FileStore.keepModelsOutOfBackup()
        #if os(iOS)
        // Versions before chunked downloads left broken attempts in the app's own temp folder.
        let tmp = FileManager.default.temporaryDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? [] where name.hasPrefix("CFNetworkDownload_") {
            try? FileManager.default.removeItem(at: tmp.appending(path: name))
        }
        #endif
    }

    // MARK: Queries

    var speechModels: [ModelDescriptor] { ModelCatalog.speech + custom.filter { $0.kind == .speech } }
    var languageModels: [ModelDescriptor] { ModelCatalog.language + custom.filter { $0.kind == .language } }

    /// The largest Whisper on the device, or the usual one to download.
    var bestWhisper: ModelDescriptor? {
        speechModels.filter { $0.runtime == .whisperKit && isReady($0) }.max { $0.approxSizeMB < $1.approxSizeMB } ?? descriptor(ModelCatalog.defaultWhisperID)
    }

    func descriptor(_ id: String) -> ModelDescriptor? {
        (ModelCatalog.speech + ModelCatalog.tinyPacks + ModelCatalog.language + ModelCatalog.image + [ModelCatalog.retiredImage] + custom).first { $0.id == id }
    }

    func isReady(_ m: ModelDescriptor) -> Bool {
        m.isBuiltIn || installed[m.id] != nil
    }

    func localURL(for id: String) -> URL? {
        guard let entry = installed[id] else { return nil }
        return FileStore.modelsDir.appending(path: entry.relativePath)
    }

    var totalInstalledBytes: Int64 { installed.values.reduce(0) { $0 + $1.bytes } }

    /// Short human status for built-in system models.
    func systemAvailability(_ m: ModelDescriptor) -> String? {
        switch m.runtime {
        case .appleFoundation:
            #if canImport(FoundationModels)
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.deviceNotEligible): return loc("Устройство не поддерживает Apple Intelligence")
            case .unavailable(.appleIntelligenceNotEnabled): return loc("Включите Apple Intelligence в Настройках")
            case .unavailable(.modelNotReady): return loc("Модель ещё загружается системой")
            default: return loc("Недоступно")
            }
            #else
            return loc("Недоступно")
            #endif
        case .appleSpeech:
            return nil
        case .llamaCpp:
            #if canImport(llama)
            return nil
            #else
            return loc("llama.cpp недоступен в симуляторе — запустите на iPhone или Mac")
            #endif
        case .whisperKit, .tinyASR, .gigaAM, .diffusion:
            return nil
        }
    }

    // MARK: Download

    /// Starts a download or continues an interrupted one.
    func download(_ m: ModelDescriptor) {
        guard downloads[m.id] == nil, !m.isBuiltIn else { return }
        let saved = partials[m.id]
        downloads[m.id] = DownloadState(received: saved?.received ?? 0, total: saved?.total ?? 0)
        partials[m.id] = Partial(received: saved?.received ?? 0, total: saved?.total ?? 0, paused: false)
        save()
        lastError = nil
        let previous = downloadTasks[m.id]
        let run = UUID()
        runs[m.id] = run
        downloadTasks[m.id] = Task { [weak self] in
            // A paused run may still be closing the same files.
            await previous?.value
            guard let self, self.runs[m.id] == run else { return }
            var failure: Error?
            repeat {
                while self.isHeld, self.runs[m.id] == run {
                    self.downloads[m.id]?.phase = .held
                    try? await Task.sleep(for: .seconds(1))
                }
                guard self.runs[m.id] == run else { return }
                self.downloads[m.id]?.phase = .downloading
                failure = nil
                do { try await self.performDownload(m) } catch { failure = error }
                // Left the Wi-Fi in the middle: not an error, it goes on when there is one again.
            } while failure.map(ChunkedDownloader.isTransient) == true && self.isHeld && self.runs[m.id] == run
            guard self.runs[m.id] == run else { return }
            if let failure {
                self.remember(m.id)
                // Network trouble continues by itself later; anything else waits for the user.
                self.partials[m.id]?.paused = !ChunkedDownloader.isTransient(failure)
                self.lastError = "\(m.name): \(failure.localizedDescription)"
            } else {
                self.partials[m.id] = nil
            }
            self.downloads[m.id] = nil
            self.downloadTasks[m.id] = nil
            self.save()
        }
    }

    /// Stops the download and keeps everything received so far.
    func pauseDownload(_ id: String) {
        guard downloads[id] != nil else { return }
        remember(id)
        partials[id]?.paused = true
        runs[id] = nil
        downloadTasks[id]?.cancel()
        downloads[id] = nil
        save()
    }

    /// Stops the download and frees the space it took.
    func discardDownload(_ id: String) {
        let previous = downloadTasks[id]
        previous?.cancel()
        runs[id] = nil
        downloads[id] = nil
        partials[id] = nil
        save()
        let dir = folder(for: id, runtime: descriptor(id)?.runtime ?? .llamaCpp)
        downloadTasks[id] = Task {
            await previous?.value
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Continues downloads cut off by the network or by the app being closed.
    func resumeInterrupted() {
        for (id, partial) in partials where !partial.paused && downloads[id] == nil {
            if let m = descriptor(id) { download(m) }
        }
    }

    private func remember(_ id: String) {
        guard let d = downloads[id], d.total > 0 else { return }
        partials[id]?.received = d.received
        partials[id]?.total = d.total
    }

    private func folder(for id: String, runtime: ModelDescriptor.Runtime) -> URL {
        FileStore.modelsDir.appending(path: "\(Self.shelf(runtime))/\(id)", directoryHint: .isDirectory)
    }

    private static func shelf(_ runtime: ModelDescriptor.Runtime) -> String {
        switch runtime {
        case .whisperKit: "whisperkit"
        case .tinyASR: "tinyasr"
        case .gigaAM: "gigaam"
        case .diffusion: "diffusion"
        default: "gguf"
        }
    }

    private struct PlannedFile {
        var item: ChunkedDownloader.Item
        var bytes: Int64
        var name: String { item.destination.lastPathComponent }
    }

    private func performDownload(_ m: ModelDescriptor) async throws {
        let dir = folder(for: m.id, runtime: m.runtime)
        let downloader = ChunkedDownloader()
        defer { downloader.invalidate() }

        let plan = try await makePlan(m, dir: dir, downloader: downloader)
        try prepare(dir, for: plan)

        var total = plan.reduce(0) { $0 + $1.bytes }
        var completed: Int64 = 0
        downloads[m.id]?.total = total
        for file in plan {
            try Task.checkCancellation()
            let dest = file.item.destination
            if !FileManager.default.fileExists(atPath: dest.path) {
                downloads[m.id]?.currentFile = file.name
                let base = completed
                try await downloader.download(file.item) { [weak self] received, phase in
                    Task { @MainActor in self?.report(m.id, received: base + received, phase: phase) }
                }
            }
            let actual = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? file.bytes
            completed += actual
            total += actual - file.bytes
            downloads[m.id]?.received = completed
            downloads[m.id]?.total = total
        }
        try Task.checkCancellation()
        if m.runtime == .tinyASR {
            let packed = plan.map(\.item.destination)
            try await Task.detached {
                for f in packed { try Gunzip.unpack(f, to: f.deletingPathExtension()) }
                // Only now: a run cut off in the middle finds them and unpacks again.
                for f in packed { try FileManager.default.removeItem(at: f) }
            }.value
        }
        try? FileManager.default.removeItem(at: dir.appending(path: Self.manifestName))

        let relative = "\(Self.shelf(m.runtime))/\(m.id)" + (m.runtime.isFolder ? "" : "/\(plan.first?.name ?? "")")
        installed[m.id] = Installed(id: m.id, relativePath: relative, bytes: FileStore.sizeOfDirectory(dir), installedAt: .now)
        save()
    }

    private func report(_ id: String, received: Int64, phase: ChunkedDownloader.Phase) {
        guard var d = downloads[id] else { return }
        d.received = max(d.received, received)
        d.phase = phase
        downloads[id] = d
        if Date.now.timeIntervalSince(lastRemembered) > 5 {
            lastRemembered = .now
            remember(id)
            save()
        }
    }

    private func makePlan(_ m: ModelDescriptor, dir: URL, downloader: ChunkedDownloader) async throws -> [PlannedFile] {
        let hf = HuggingFaceClient()
        let waiting = { [weak self] in
            guard let self else { return }
            self.downloads[m.id]?.phase = .waiting
        }
        func authorized(_ url: URL) -> URLRequest {
            var r = URLRequest(url: url)
            hf.authorize(&r)
            return r
        }
        func unlisted(_ url: URL, name: String, authorize: Bool) async throws -> PlannedFile {
            let request = authorize ? authorized(url) : URLRequest(url: url)
            let bytes = try await downloader.size(of: request, onWait: waiting) ?? 0
            return PlannedFile(item: .init(request: request, destination: dir.appending(path: name)), bytes: bytes)
        }

        if let direct = m.directURL {
            return [try await unlisted(direct, name: direct.lastPathComponent, authorize: false)]
        }
        guard let repo = m.repo, let path = m.path else { throw HuggingFaceClient.HFError.notFound }
        let revision = m.revision ?? "main"
        if m.runtime == .tinyASR {
            let wanted = ModelCatalog.tinyFiles(m)
            let files = try await downloader.retrying(onWait: waiting) { try await hf.listFiles(repo: repo, path: "models", revision: revision) }.filter { wanted.contains($0.name) }
            guard files.count == wanted.count else { throw HuggingFaceClient.HFError.notFound }
            return files.map { f in
                PlannedFile(item: .init(request: authorized(hf.downloadURL(repo: repo, path: f.path, revision: revision)), destination: dir.appending(path: f.name),
                                        size: f.bytes, sha256: f.lfs?.oid), bytes: f.bytes)
            }
        }
        let isFolder = m.runtime.isFolder
        let files = try await downloader.retrying(onWait: waiting) { try await hf.listFiles(repo: repo, path: isFolder ? path : nil, revision: revision) }
            .filter { isFolder ? !$0.name.hasPrefix(".") && !$0.path.hasPrefix("VAEEncoder") : $0.path == path }
        guard !files.isEmpty else { throw HuggingFaceClient.HFError.notFound }
        let known = isFolder ? nil : m.sha256
        var plan = files.map { f in
            let name = !isFolder ? f.name : path.isEmpty ? f.path : String(f.path.dropFirst(path.count + 1))
            return PlannedFile(item: .init(request: authorized(hf.downloadURL(repo: repo, path: f.path, revision: revision)), destination: dir.appending(path: name),
                                           size: f.bytes, sha256: known ?? f.lfs?.oid), bytes: f.bytes)
        }
        if isFolder, let tok = m.tokenizerRepo {
            for name in ["tokenizer.json", "tokenizer_config.json"] {
                plan.append(try await unlisted(hf.downloadURL(repo: tok, path: name, revision: m.tokenizerRevision ?? "main"), name: name, authorize: true))
            }
        }
        return plan
    }

    private static let manifestName = ".download"

    /// Keeps what an earlier attempt left behind only if it belongs to the same files.
    private func prepare(_ dir: URL, for plan: [PlannedFile]) throws {
        let manifest = Data(plan.map { "\($0.item.destination.path.dropFirst(dir.path.count)) \($0.bytes) \($0.item.sha256 ?? "")" }.joined(separator: "\n").utf8)
        let url = dir.appending(path: Self.manifestName)
        if (try? Data(contentsOf: url)) == manifest { return }
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try manifest.write(to: url, options: .atomic)
    }

    // MARK: Custom models

    /// Registers a model from an arbitrary Hugging Face repo file/folder.
    @discardableResult
    func addCustom(repo: String, path: String, runtime: ModelDescriptor.Runtime, bytes: Int64, tokenizerRepo: String? = nil) -> ModelDescriptor {
        let name = runtime == .whisperKit ? path : (path as NSString).deletingPathExtension
        let id = "custom-" + (repo + "/" + path).lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        let m = ModelDescriptor(id: id, name: name, subtitle: repo, kind: runtime == .whisperKit ? .speech : .language, runtime: runtime,
                                repo: repo, path: path, tokenizerRepo: tokenizerRepo, approxSizeMB: Int(bytes / 1_000_000),
                                languages: "—", minRAMGB: 0, isCustom: true)
        custom.removeAll { $0.id == id }
        custom.append(m)
        save()
        return m
    }

    @discardableResult
    func addCustom(url: URL) -> ModelDescriptor {
        let file = url.lastPathComponent
        let id = "custom-url-" + file.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        let m = ModelDescriptor(id: id, name: (file as NSString).deletingPathExtension, subtitle: url.host() ?? "URL", kind: .language,
                                runtime: .llamaCpp, directURL: url, approxSizeMB: 0, languages: "—", minRAMGB: 0, isCustom: true)
        custom.removeAll { $0.id == id }
        custom.append(m)
        save()
        return m
    }

    /// Imports a local .gguf picked from Files.
    func importGGUF(from url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let file = url.lastPathComponent
        let id = "custom-file-" + file.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        let dir = folder(for: id, runtime: .llamaCpp)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: dir.appending(path: file))
        let bytes = FileStore.sizeOfDirectory(dir)
        let m = ModelDescriptor(id: id, name: (file as NSString).deletingPathExtension, subtitle: loc("Импорт из Файлов"), kind: .language,
                                runtime: .llamaCpp, approxSizeMB: Int(bytes / 1_000_000), languages: "—", minRAMGB: 0, isCustom: true)
        custom.removeAll { $0.id == id }
        custom.append(m)
        installed[id] = Installed(id: id, relativePath: "gguf/\(id)/\(file)", bytes: bytes, installedAt: .now)
        save()
    }

    func delete(_ m: ModelDescriptor) {
        try? FileManager.default.removeItem(at: folder(for: m.id, runtime: m.runtime))
        installed[m.id] = nil
        if m.isCustom { custom.removeAll { $0.id == m.id } }
        save()
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: registryURL),
              let reg = try? JSONDecoder().decode(Registry.self, from: data) else { return }
        // Drop entries whose files were removed (e.g. storage cleanup).
        installed = reg.installed.filter { FileManager.default.fileExists(atPath: FileStore.modelsDir.appending(path: $0.value.relativePath).path) }
        custom = reg.custom
        partials = reg.partials ?? [:]
    }

    private func save() {
        let reg = Registry(installed: installed, custom: custom, partials: partials)
        if let data = try? JSONEncoder().encode(reg) { try? data.write(to: registryURL, options: .atomic) }
    }
}
