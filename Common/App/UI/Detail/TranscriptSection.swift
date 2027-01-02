import SwiftUI

struct TranscriptSection: View {
    @Bindable var recording: Recording
    @Environment(AppModel.self) private var app
    var tint: Color
    @Binding var showRetranscribe: Bool
    @Environment(AudioPlayer.self) private var player
    @Binding var editing: Bool
    @State private var draft: [TranscriptSegment] = []

    var body: some View {
        if let transcript = recording.transcript {
            VStack(alignment: .leading, spacing: 14) {
                header(transcript)
                if let p = app.splitting[recording.id] { ProgressView(value: p) { Text("Различаю голоса").font(.caption) }.tint(.primary) }
                if editing {
                    editor
                } else {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(transcript.segments) { seg in
                            SegmentRow(segment: seg, recording: recording, audio: recording.hasAudio ? recording.audioURL : nil, tint: tint)
                        }
                    }
                }
            }
        } else {
            CallToAction(recording: recording, tint: tint)
        }
    }

    private func header(_ t: Transcript) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    Section("Текущая") {
                        Text("\(t.engineName) · \(t.createdAt.formatted(date: .abbreviated, time: .shortened))\(t.isEdited ? loc(" · изменена") : "")")
                    }
                    if recording.hasAudio {
                        Button { Task { await app.splitVoices(recording) } } label: { Label("Разделить по голосам", systemImage: "person.2") }
                            .disabled(app.splitting[recording.id] != nil)
                    }
                    if !recording.transcriptHistory.isEmpty {
                        Section("Предыдущие версии") {
                            ForEach(recording.transcriptHistory) { old in
                                Button("\(old.engineName) · \(old.createdAt.formatted(date: .abbreviated, time: .shortened))") {
                                    withAnimation { recording.restoreTranscript(old); app.findPromises(in: recording) }
                                }
                            }
                        }
                    }
                } label: {
                    Text(t.engineName + (t.isEdited ? loc(" · изменена") : ""))
                        .font(.caption)
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .fixedSize()

                Spacer()

                if editing {
                    Button("Отмена") { withAnimation { editing = false } }
                        .buttonStyle(.bordered)
                    Button("Готово") { save() }
                        .buttonStyle(.ink)
                        .tint(tint)
                } else {
                    Button { showRetranscribe = true } label: { Image(systemName: "arrow.triangle.2.circlepath").imageScale(.small) }
                        .disabled(!recording.hasAudio)
                        .buttonStyle(.bordered)
                        .help("Распознать заново другой моделью")
                    Button {
                        draft = t.segments
                        withAnimation { editing = true }
                    } label: { Label("Править", systemImage: "pencil") }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach($draft) { $seg in
                VStack(alignment: .leading, spacing: 6) {
                    Text(TimeFormat.short(seg.start))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(tint)
                    TextField("Текст", text: $seg.text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.body)
                }
                .glassCard(cornerRadius: 20, padding: 14)
            }
            Text("Правки сохраняются в этой версии. Анализ можно пересоздать после правок.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func save() {
        guard var t = recording.transcript else { return }
        t.segments = draft.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        // Word timings no longer match edited text.
        for i in t.segments.indices where t.segments[i].words != nil {
            let joined = t.segments[i].words!.map(\.text).joined(separator: " ")
            if joined.replacingOccurrences(of: " ", with: "") != t.segments[i].text.replacingOccurrences(of: " ", with: "") {
                t.segments[i].words = nil
            }
        }
        t.isEdited = true
        recording.transcript = t
        app.findPromises(in: recording)
        withAnimation { editing = false }
    }
}

private struct SegmentRow: View {
    var segment: TranscriptSegment
    var recording: Recording
    /// nil when the text was typed.
    var audio: URL?
    var tint: Color
    @Environment(AudioPlayer.self) private var player

    var body: some View {
        let now = player.currentTime
        let active = audio != nil && player.loadedURL == audio && player.duration > 0 && (player.isPlaying || now > 0) && now >= segment.start && now < segment.end + 0.15
        // Not a button: names inside the text have to be tapped on their own.
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(TimeFormat.short(segment.start))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(active ? tint : .secondary)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                if let speaker = segment.speaker {
                    VoiceName(name: speaker, recording: recording, tint: tint)
                }
                LinkedText(active ? highlighted(now) : AttributedString(segment.text))
                    .font(.reading)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background {
            if active {
                Rectangle().fill(Theme.ink).frame(width: 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .contentShape(.rect)
        .onTapGesture { listen() }
        .accessibilityAction(named: "Слушать с этого места") { listen() }
        .animation(.easeOut(duration: 0.25), value: active)
    }

    private func listen() {
        if let audio { player.seek(in: audio, to: segment.start, autoplay: true) }
    }

    /// Karaoke: spoken words full color, upcoming words dimmed.
    private func highlighted(_ now: Double) -> AttributedString {
        guard let words = segment.words, !words.isEmpty else { return AttributedString(segment.text) }
        var out = AttributedString()
        for (i, w) in words.enumerated() {
            var piece = AttributedString((i == 0 ? "" : " ") + w.text)
            if w.start <= now {
                piece.foregroundColor = .primary
                if now < w.end { piece.underlineStyle = .single }
            } else {
                piece.foregroundColor = .secondary
            }
            out += piece
        }
        return out
    }
}

/// Who says the line. One answer names the voice in the whole recording.
private struct VoiceName: View {
    var name: String
    var recording: Recording
    var tint: Color
    @Environment(AppModel.self) private var app
    @State private var typing = false
    @State private var new = ""

    var body: some View {
        Menu {
            Button(VoiceTurns.me) { app.nameVoice(name, VoiceTurns.me, in: recording) }
            ForEach(app.people.prefix(12), id: \.self) { p in Button(p) { app.nameVoice(name, p, in: recording) } }
            Button("Другое имя…") { new = ""; typing = true }
        } label: {
            Text(name).font(.caption.weight(.bold)).foregroundStyle(tint)
        }
        .menuStyle(.button).buttonStyle(.plain).fixedSize()
        .accessibilityLabel("Говорит \(name). Изменить имя")
        .alert("Чей это голос?", isPresented: $typing) {
            TextField("Имя", text: $new)
            Button("Сохранить") { app.nameVoice(name, new, in: recording) }
            Button("Отмена", role: .cancel) {}
        }
    }
}
