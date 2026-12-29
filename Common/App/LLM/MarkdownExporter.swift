import Foundation

/// Renders a recording as a clean, portable Markdown note.
@MainActor
enum MarkdownExporter {
    static func markdown(for r: Recording, includeTranscript: Bool = true) -> String {
        var md: [String] = []
        let a = r.analysis
        md.append("# 🎙 \(r.title)")
        md.append("")
        var meta = ["📅 \(r.createdAt.formatted(date: .long, time: .shortened))", "⏱ \(TimeFormat.short(r.duration))"]
        if let t = r.transcript { meta.append(SpeechLanguage.display(t.language)) }
        md.append(meta.joined(separator: " · "))
        md.append("")

        if let a {
            if !a.tldr.isEmpty {
                md.append("> **TL;DR:** \(a.tldr)")
                md.append("")
            }
            let stars = String(repeating: "★", count: a.importance / 2) + String(repeating: "☆", count: 5 - a.importance / 2)
            md.append(loc("**Настроение:** \(a.moodEmoji) \(a.sentiment.label) (\(String(format: "%+.1f", a.sentiment.score))) · **Важность:** \(stars) \(a.importance)/10"))
            if !a.sentiment.emotions.isEmpty { md.append(loc("**Эмоции:** ") + a.sentiment.emotions.joined(separator: ", ")) }
            if !a.tags.isEmpty { md.append(loc("**Теги:** ") + a.tags.map { "#\($0.replacingOccurrences(of: " ", with: "_"))" }.joined(separator: " ")) }
            md.append("")

            if !a.summary.isEmpty {
                md.append(loc("## Главное"))
                a.summary.forEach { md.append("- \($0)") }
                md.append("")
            }
            if !a.entities.isEmpty {
                md.append(loc("## Сущности"))
                for kind in RecordingAnalysis.EntityKind.allCases {
                    let items = a.entities.filter { $0.kind == kind }
                    guard !items.isEmpty else { continue }
                    md.append("- **\(kind.title):** " + items.map { $0.detail.isEmpty ? $0.name : "\($0.name) (\($0.detail))" }.joined(separator: ", "))
                }
                md.append("")
            }
            if !a.keyMoments.isEmpty {
                md.append(loc("## Ключевые моменты"))
                a.keyMoments.forEach { m in md.append("- " + (m.time.map { "`\(TimeFormat.short($0))` " } ?? "") + m.text) }
                md.append("")
            }
            let promises = r.promises.filter { r.state($0).rating != -1 }
            if !promises.isEmpty, Blocks.exportsTasks {
                md.append(loc("## Обещания"))
                for p in promises {
                    let who = p.mine ? loc("Я → \(p.person.isEmpty ? "?" : p.person)") : loc("\(p.person.isEmpty ? "?" : p.person) → мне")
                    md.append((r.state(p).done ? "- [x] " : "- [ ] ") + "**\(who):** \(p.text)" + (p.due.map { loc(" (до \($0.formatted(date: .abbreviated, time: .omitted)))") } ?? ""))
                }
                md.append("")
            }
            if !a.actionItems.isEmpty, Blocks.exportsTasks {
                md.append(loc("## Задачи"))
                a.actionItems.forEach { md.append((r.state(.action, $0).done ? "- [x] " : "- [ ] ") + $0) }
                md.append("")
            }
            if !a.followUps.isEmpty, Blocks.exportsTasks {
                md.append(loc("## Фоллоуапы"))
                a.followUps.forEach { md.append((r.state(.followUp, $0).done ? "- [x] " : "- [ ] ") + $0) }
                md.append("")
            }
            if !a.perspectives.isEmpty {
                md.append(loc("## Взгляд со стороны"))
                for p in a.perspectives {
                    md.append("### \(icon(p.kind)) \(p.kind.title)")
                    md.append(p.text)
                    md.append("")
                }
                if a.perspective(.doctor) != nil {
                    md.append(loc("_Не является медицинской консультацией._"))
                    md.append("")
                }
            }
        }

        let added = FollowUpStore.shared[r.id]?.questions.filter { $0.fact != nil } ?? []
        if !added.isEmpty {
            md.append(loc("## Дополнено"))
            added.forEach { md.append("- **\(QuestionTranslations.shared.shown($0.text))** \($0.fact ?? "")") }
            md.append("")
        }

        if includeTranscript, let t = r.transcript {
            md.append(loc("## Транскрипт"))
            md.append("")
            for s in t.segments {
                let who = s.speaker.map { "**\($0):** " } ?? ""
                md.append("`\(TimeFormat.short(s.start))` \(who)\(s.text)")
                md.append("")
            }
        }
        md.append("---")
        md.append(loc("_Создано в Murmeow") + (a.map { " · \($0.modelName)" } ?? "") + "_")
        return md.joined(separator: "\n")
    }

    static func plainTranscript(for r: Recording) -> String {
        guard let t = r.transcript else { return "" }
        return t.segments.map { "[\(TimeFormat.short($0.start))] " + ($0.speaker.map { "\($0): " } ?? "") + $0.text }.joined(separator: "\n\n")
    }

    static func icon(_ k: RecordingAnalysis.PerspectiveKind) -> String {
        switch k {
        case .psychologist: "🧠"
        case .doctor: "🩺"
        case .interlocutor: "💬"
        }
    }

    /// Writes share-ready files to a temp folder and returns their URLs.
    static func exportFiles(for r: Recording, audio: Bool, markdown: Bool, transcript: Bool) -> [URL] {
        // Called from view bodies, so keep it cheap: small text writes + a hard link for audio.
        let dir = FileStore.tempDir.appending(path: "export-\(r.id.uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = safeName(r.title)
        var urls: [URL] = []
        if markdown {
            let u = dir.appending(path: "\(base).md")
            try? Self.markdown(for: r).write(to: u, atomically: true, encoding: .utf8)
            urls.append(u)
        }
        if transcript, r.transcript != nil {
            let u = dir.appending(path: loc("\(base) — транскрипт.txt"))
            try? plainTranscript(for: r).write(to: u, atomically: true, encoding: .utf8)
            urls.append(u)
        }
        if audio, r.hasAudio {
            let u = dir.appending(path: "\(base).m4a")
            if !FileManager.default.fileExists(atPath: u.path) {
                if (try? FileManager.default.linkItem(at: r.audioURL, to: u)) == nil {
                    try? FileManager.default.copyItem(at: r.audioURL, to: u)
                }
            }
            urls.append(u)
        }
        return urls
    }

    static func safeName(_ s: String) -> String {
        let cleaned = s.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        return String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces).isEmpty ? "Murmeow" : String(cleaned.prefix(80))
    }
}
