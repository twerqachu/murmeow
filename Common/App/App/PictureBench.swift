#if DEBUG
import Foundation

/// `Murmur -MurmurPictureBench notes.txt -MurmurBenchModel <gguf> -MurmurBenchDiffusion <folder> -MurmurBenchOut <folder>`
/// Draws every line of the file in every style the way the app does and quits. Nothing is stored in the library.
enum PictureBench {
    /// `-MurmurDraw YES` together with `-MurmurShots`: the pages are shown with pictures made by the app's own queue,
    /// each one drawn, then drawn again from another idea and in another style.
    @MainActor static func drawIfAsked(_ app: AppModel, _ recordings: [Recording]) async {
        guard UserDefaults.standard.bool(forKey: "MurmurDraw"), ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else { return }
        for (i, r) in recordings.enumerated() {
            let steps: [(PictureStyle, Bool)] = [(.pixel, true), (.cartoon, true), (PictureStyle.allCases[i % 3], false)]
            for (style, new) in steps {
                let start = Date()
                var last = ""
                app.processing.enqueue(r, .picture(style, newScene: new))
                while let s = app.processing.stage(for: r.id) {
                    if s.label.prefix(12) != last.prefix(12) { print("[Murmur] stage", s.label) }
                    last = s.label
                    try? await Task.sleep(for: .milliseconds(50))
                }
                print("[Murmur] drew", i, style.rawValue, String(format: "%.1f s", Date().timeIntervalSince(start)), "|", r.picture?.scene ?? "nothing", "|", app.processing.pictureErrors[r.id] ?? "no error")
            }
        }
    }

    /// `-MurmurPictureTime YES`, for a phone: downloads the drawing model if it is missing and times one scene in every
    /// style. The app stays open; nothing is stored in the library.
    @MainActor static func timeIfAsked(_ app: AppModel) async {
        guard UserDefaults.standard.bool(forKey: "MurmurPictureTime"), let m = app.models.descriptor(ModelCatalog.defaultImageID) else { return }
        func left() -> String { "\(ProcessInfo.processInfo.physicalMemory / 1_000_000) MB in all, thermal \(ProcessInfo.processInfo.thermalState.rawValue)" }
        print("[Murmur] picture time:", left(), "model ready:", app.models.isReady(m))
        if !app.models.isReady(m) {
            let start = Date()
            app.models.download(m)
            while app.models.downloads[m.id] != nil { try? await Task.sleep(for: .seconds(1)) }
            print("[Murmur] downloaded in", Int(Date().timeIntervalSince(start)), "s", app.models.lastError ?? "")
        }
        guard let folder = app.models.localURL(for: m.id) else { print("[Murmur] picture time over: no model"); return }
        var scene = "a man fixing a bicycle chain with a young boy"
        #if canImport(llama)
        if let llm = app.models.languageModels.first(where: { $0.runtime == .llamaCpp && app.models.isReady($0) }), let url = app.models.localURL(for: llm.id) {
            let engine = LlamaEngine(modelURL: url, displayName: llm.name)
            for _ in 0..<2 {
                let start = Date()
                if let s = try? await SceneWriter.scene(for: "Сегодня наконец починил велосипед, весь вечер провозился в гараже, цепь меняли вместе с сыном.", engine: engine) { scene = s }
                print("[Murmur] scene by", llm.name, String(format: "%.1f s", Date().timeIntervalSince(start)), "|", scene)
            }
            await engine.unload()
        }
        #endif
        for round in 0..<2 {
            for style in PictureStyle.allCases {
                let start = Date()
                do {
                    let image = try await ImageEngine(folder: folder).draw(style.prompt(scene), avoiding: style.avoided, seed: 1)
                    let drawn = Date().timeIntervalSince(start)
                    let size = await Task.detached { style.finish(image).png?.count ?? 0 }.value
                    print("[Murmur] round", round, style.rawValue, String(format: "%.2f s + %.2f s", drawn, Date().timeIntervalSince(start) - drawn), size, "bytes")
                } catch { print("[Murmur] not drawn:", error) }
            }
        }
        print("[Murmur] picture time over:", left())
    }

    static func runIfAsked() async {
        let d = UserDefaults.standard
        guard let path = d.string(forKey: "MurmurPictureBench"), let llm = d.string(forKey: "MurmurBenchModel"),
              let folder = d.string(forKey: "MurmurBenchDiffusion"), let out = d.string(forKey: "MurmurBenchOut") else { return }
        #if canImport(llama)
        let notes = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        let engine = LlamaEngine(modelURL: URL(fileURLWithPath: llm), displayName: "bench")
        var scenes: [(String, String)] = []
        for n in notes {
            let start = Date()
            do {
                let first = try await SceneWriter.scene(for: n, engine: engine), read = Date().timeIntervalSince(start)
                let second = try await SceneWriter.scene(for: n, instead: first, engine: engine)
                scenes.append((first, second))
                print("[Murmur]", String(format: "%.1f s", read), "|", n.prefix(60), "|", first, "|", second)
            } catch { print("[Murmur] no scene:", error); scenes.append(("", "")) }
        }
        await engine.unload()
        let painter = ImageEngine(folder: URL(fileURLWithPath: folder))
        for (i, s) in scenes.enumerated() where !s.0.isEmpty {
            for style in PictureStyle.allCases {
                let start = Date()
                do {
                    let image = try await painter.draw(style.prompt(s.0), avoiding: style.avoided, seed: UInt64(i))
                    let drawn = Date().timeIntervalSince(start)
                    try style.finish(image).png?.write(to: URL(fileURLWithPath: "\(out)/\(i)-\(style.rawValue).png"))
                    print("[Murmur]", i, style.rawValue, String(format: "%.2f s + %.2f s", drawn, Date().timeIntervalSince(start) - drawn))
                } catch { print("[Murmur] not drawn:", error) }
            }
        }
        #endif
        exit(0)
    }
}
#endif
