#if DEBUG
import AppKit
import SwiftData
import SwiftUI

extension Notification.Name { static let openName = Notification.Name("MurmurOpenName") }

/// Taps on text are ignored in a window that is not in front; these always say they are.
private final class Window: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

private final class Host<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// `Murmur -MurmurShots <folder> [-MurmurClicks "0:120,300;0:200,410"]` draws the pages of the library into files,
/// clicking first where asked: number of the recording (10 more for its Markdown), x, y from the top. Works with the
/// screen locked, but such clicks do not reach what is inside a scroll view, so names on the page itself are opened
/// with `-MurmurNames "0:person:Катя;0:date:завтра"`.
@MainActor
enum ViewBench {
    static func runIfAsked(_ app: AppModel) async {
        let d = UserDefaults.standard
        guard let dir = d.string(forKey: "MurmurShots") else { return }
        // Notes with their names: `[{text, title, days, items: [{kind, name, who}]}]`. Only into a library of its own.
        if let path = d.string(forKey: "MurmurSeed"), ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil, let data = FileManager.default.contents(atPath: path) {
            struct Item: Decodable { var kind, name, who: String }
            struct Note: Decodable { var text, title: String; var days: Double; var items: [Item] }
            for n in (try? JSONDecoder().decode([Note].self, from: data)) ?? [] {
                let rec = Recording(title: n.title, createdAt: .now.addingTimeInterval(-n.days * 86_400 - 600), duration: Double(n.text.count) / 14, source: .typed)
                rec.transcript = Transcript(engineName: "", modelID: "", language: "ru", segments: [.init(start: 0, end: Double(n.text.count) / 14, text: n.text)])
                rec.analysis = RecordingAnalysis(title: n.title, tldr: n.text, summary: [], sentiment: .init(score: 0, label: "", emotions: []), importance: 5, people: [], keyMoments: [], actionItems: [], tags: [], perspectives: [],
                                                 entitiesStore: n.items.map { .init(kind: .init(rawValue: $0.kind) ?? .other, name: $0.name, detail: $0.who) }, followUpsStore: [], modelName: "", language: "ru")
                app.context.insert(rec)
            }
            try? app.context.save()
        }
        if d.bool(forKey: "MurmurBoard") { await board(app, dir); exit(0) }
        let clicks = (d.string(forKey: "MurmurClicks") ?? "").split(separator: ";").map { $0.split(whereSeparator: { ":,".contains($0) }).compactMap { Double($0) } }
        let all = ((try? app.context.fetch(FetchDescriptor<Recording>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []).filter { $0.transcript != nil }
        await PictureBench.drawIfAsked(app, all)
        // The whole app: a recording opened from the list, a name in it, and back again. This is where macOS 26 has crashed before.
        if let c = d.string(forKey: "MurmurRoot")?.split(separator: ",").compactMap({ Double($0) }), c.count == 2, let r = all.last {
            let w = window(app, RootView())
            try? await Task.sleep(for: .seconds(2))
            save(w, "\(dir)/root.png")
            await click(w, c[0], c[1])
            try? await Task.sleep(for: .seconds(2))
            save(w, "\(dir)/root-page.png")
            for ref in [EntityRef(kind: .place, name: "Карелия"), EntityRef(kind: .date, name: "завтра", said: r.createdAt), EntityRef(kind: .person, name: "Жена")] {
                NotificationCenter.default.post(name: .openName, object: ref)
                try? await Task.sleep(for: .seconds(1.5))
            }
            save(w, "\(dir)/root-name.png")
            print("[Murmur] still alive")
            exit(0)
        }
        for (i, r) in all.enumerated() {
            func page() -> NSWindow { window(app, NavigationStack {
                RecordingDetailView(recording: r)
                    .navigationDestination(for: UUID.self) { id in if let r = all.first(where: { $0.id == id }) { RecordingDetailView(recording: r) } }
                    .navigationDestination(for: PersonRef.self) { PersonView(ref: $0) }
            }) }
            let w = page()
            try? await Task.sleep(for: .seconds(3))
            save(w, "\(dir)/\(i).png")
            w.close()
            for (n, c) in clicks.enumerated() where c.count >= 3 && Int(c[0]) == i {
                let w = page()
                try? await Task.sleep(for: .seconds(1.5))
                await click(w, c[1], c[2])
                try? await Task.sleep(for: .seconds(2))
                save(w, "\(dir)/\(i)-click\(n).png")
                w.close()
            }
            for (n, name) in (d.string(forKey: "MurmurNames") ?? "").split(separator: ";").map({ $0.split(separator: ":").map(String.init) }).enumerated() where name.count == 3 && Int(name[0]) == i {
                let w = page()
                try? await Task.sleep(for: .seconds(1))
                NotificationCenter.default.post(name: .openName, object: EntityRef(kind: .init(rawValue: name[1]) ?? .other, name: name[2], said: r.createdAt, recordingID: r.id))
                try? await Task.sleep(for: .seconds(1.5))
                save(w, "\(dir)/\(i)-name\(n).png")
                w.close()
            }
            let m = window(app, VStack { MarkdownText(markdown: MarkdownExporter.markdown(for: r)).linksNames(of: r) { print("[Murmur] tapped in Markdown", $0.kind, $0.name) }.padding(20); Spacer(minLength: 0) })
            try? await Task.sleep(for: .seconds(2))
            save(m, "\(dir)/\(i)-md.png")
            for c in clicks where c.count >= 3 && Int(c[0]) == 10 + i { await click(m, c[1], c[2]); try? await Task.sleep(for: .seconds(1)) }
            m.close()
        }
        exit(0)
    }

    /// Steps of `-MurmurScript`: "say" prints who says what, "ask:…" asks the library, "sync:<folder>" syncs with it, "views:<folder>" draws the new screens, "notes:<folder>" those with notes and notebooks.
    static func step(_ step: String, _ app: AppModel) async {
        guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil, Bundle.main.bundleIdentifier != "app.murmeow.voice" else { return }
        let rest = step.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        let all = (try? app.context.fetch(FetchDescriptor<Recording>())) ?? []
        if step == "say" { for r in all { print("[Murmur] ==", r.title, Int(r.duration), "s |", r.analysis?.tldr ?? "-", "\n" + (r.transcript?.timestampedText ?? "no text")) } }
        if step == "split" { for r in all { await app.splitVoices(r) } }
        if step.hasPrefix("ask:") {
            let start = Date()
            do { let a = try await app.ask(rest); print("[Murmur] ?", rest, "\n[Murmur] !", a.text ?? "nil", a.sources.map { "[\($0.id)] \($0.text)" }, "in", Date().timeIntervalSince(start)) } catch { print("[Murmur] ask failed", error) }
        }
        if step.hasPrefix("sync:") {
            FolderSync.shared.folder = { URL(fileURLWithPath: rest) }
            app.syncFolder()
            repeat { try? await Task.sleep(for: .seconds(1)) } while FolderSync.shared.isRunning
            print("[Murmur] synced", app.recordingsNewestFirst.count, FolderSync.shared.error ?? "ok")
        }
        if step.hasPrefix("views:") {
            func shoot(_ name: String, _ v: some View, _ seconds: Double = 2) async { let w = window(app, v); try? await Task.sleep(for: .seconds(seconds)); save(w, "\(rest)/\(name).png"); w.close() }
            await shoot("welcome", WelcomeView())
            await shoot("rescue", RescueView(error: "The file is not a database") {})
            await shoot("storage", NavigationStack { StorageView() })
            await shoot("licenses", NavigationStack { LicensesView() })
            await shoot("search", SearchView(query: .constant("смета")))
            await shoot("ask", AskView(question: "What did I promise?"), 25)
            if let r = all.first(where: { ($0.transcript?.voices.count ?? 0) > 1 }) { await shoot("talk", ScrollView { TranscriptSection(recording: r, tint: .primary, showRetranscribe: .constant(false), editing: .constant(false)).padding(30) }) }
        }
        if step.hasPrefix("notes:") {
            func shoot(_ name: String, _ v: some View) async { let w = window(app, v); try? await Task.sleep(for: .seconds(2)); save(w, "\(rest)/\(name).png"); w.close() }
            app.feed = .notes
            await shoot("feed", LibraryView())
            await shoot("notebooks", NotebooksView())
            if let b = NotebookStore.shared.notebooks.first(where: { $0.notes?.isEmpty == false }) { await shoot("notebook", NavigationStack { NotebookView(ref: NotebookRef(id: b.id)) }) }
            if let n = NotesStore.shared.notes.first { await shoot("note", NavigationStack { NoteView(ref: NoteRef(id: n.id)) }) }
        }
        // The real window, for the pictures in the readme: "size:1180x760", "press:600;210" and "number", which `screencapture -l` takes.
        if let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) {
            let two = rest.split(whereSeparator: { "x;".contains($0) }).compactMap { Double($0) }
            if step.hasPrefix("size:"), two.count == 2 { w.setFrame(.init(x: 60, y: 60, width: two[0], height: two[1]), display: true) }
            if step.hasPrefix("press:"), two.count == 2 { await click(w, two[0], two[1]) }
            if step.hasPrefix("number:") { print("[Murmur] window", w.windowNumber, rest) }
        }
        if step == "quit" { exit(0) }
    }

    /// The search tab with its names, and what sorting does to them.
    private static func board(_ app: AppModel, _ dir: String) async {
        let all = (try? app.context.fetch(FetchDescriptor<Recording>())) ?? []
        func settle() async { app.rebuildBoard((try? app.context.fetch(FetchDescriptor<Recording>())) ?? []); try? await Task.sleep(for: .seconds(4)) }
        let start = Date(); app.rebuildBoard(all)
        while app.board.things.isEmpty, Date().timeIntervalSince(start) < 20 { try? await Task.sleep(for: .milliseconds(10)) }
        print("[Murmur] board of", all.count, "in", Int(Date().timeIntervalSince(start) * 1000), "ms")
        let again = Date()
        if let r = all.first { r.title += " "; app.rebuildBoard(all); let was = app.board.parts[r.id]?.key; while app.board.parts[r.id]?.key == was, Date().timeIntervalSince(again) < 20 { try? await Task.sleep(for: .milliseconds(5)) } }
        print("[Murmur] one changed in", Int(Date().timeIntervalSince(again) * 1000), "ms")
        if UserDefaults.standard.bool(forKey: "MurmurTimeOnly") { return }
        for t in app.board.things { print("[Murmur]", t.minor ? "-" : "+", t.kind.rawValue, t.name, t.recordings.count, "|", t.quote?.text ?? "(\(t.detail))", "|", t.near.joined(separator: ", ")) }
        for x in app.board.days { print("[Murmur] day", x.day.formatted(.iso8601.year().month().day()), x.quote.text, x.names) }
        func shoot(_ name: String, _ v: some View) async {
            let w = window(app, v); try? await Task.sleep(for: .seconds(2)); save(w, "\(dir)/\(name).png"); w.close()
        }
        await shoot("search", SearchView(query: .constant("")))
        await shoot("query", SearchView(query: .constant(UserDefaults.standard.string(forKey: "MurmurQuery") ?? "маяк")))
        for (i, n) in (UserDefaults.standard.string(forKey: "MurmurPages") ?? "").split(separator: ",").map(String.init).enumerated() {
            if let t = app.board[n] { await shoot("page\(i)", NavigationStack { EntityPage(ref: EntityRef(kind: t.kind, name: t.name)) }) } else { print("[Murmur] no page", n) }
        }
        // In the whole app, where macOS 26 is easily upset by navigation: a page from the list, another one, and back.
        let root = window(app, RootView())
        try? await Task.sleep(for: .seconds(2))
        for t in app.board.things.prefix(3) { NotificationCenter.default.post(name: .openName, object: EntityRef(kind: t.kind, name: t.name)); try? await Task.sleep(for: .seconds(1.2)) }
        save(root, "\(dir)/root.png")
        NotificationCenter.default.post(name: .openName, object: nil)
        try? await Task.sleep(for: .seconds(1)); print("[Murmur] still alive"); root.close()
        func state(_ n: String) -> String { app.board[n].map { "\($0.kind.rawValue)×\($0.recordings.count) \(EntityMarks.shared[$0.id]?.rawValue ?? "")" } ?? "none" }
        if let a = app.board.things.first(where: { $0.kind == .place }), let b = app.board.things.first(where: { $0.kind == .organization }) {
            print("[Murmur] before", a.name, state(a.name), b.name, state(b.name))
            EntityMarks.shared[b.name] = .pinned
            app.sort([a.name, b.name], as: .product); await settle(); print("[Murmur] sorted", state(a.name), state(b.name))
            app.merge([a.name, b.name]); await settle(); print("[Murmur] merged", state(a.name), state(b.name), app.toast ?? "")
            EntityMarks.shared[a.name] = .hidden; print("[Murmur] hidden", state(a.name))
        }
    }

    static func shoot(_ app: AppModel, _ view: some View, _ path: String, _ width: Double, _ height: Double) {
        let w = window(app, view.frame(width: width, height: height))
        w.contentView?.layoutSubtreeIfNeeded()
        save(w, path)
        w.close()
    }

    static func window(_ app: AppModel, _ view: some View) -> NSWindow {
        let w = Window(contentRect: .init(x: 0, y: 0, width: 780, height: 1500), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.acceptsMouseMovedEvents = true
        w.contentView = Host(rootView: view.frame(width: 780, height: 1500).background(Theme.paper).tint(StyleStore.shared.accent)
            .environment(app).environment(app.models).environment(app.processing).environment(app.player).environment(app.recorder).modelContainer(app.container))
        w.setFrameOrigin(.init(x: 0, y: 0)); w.makeKeyAndOrderFront(nil)
        return w
    }

    static func save(_ w: NSWindow, _ path: String) {
        guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    static func click(_ w: NSWindow, _ x: Double, _ y: Double) async {
        w.makeKey()
        let at = NSPoint(x: x, y: (w.contentView?.bounds.height ?? 0) - y)
        for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0) { NSApp.sendEvent(e) }
            try? await Task.sleep(for: .milliseconds(60))
        }
    }
}
#endif
