import SwiftUI

/// "Напомнить?": what Murmur understood, open to correction. Nothing is scheduled before a yes.
struct ReminderAskSheet: View {
    var recording: UUID
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let asked = ReminderStore.shared.asked(for: recording)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Напомнить?").font(.title3.weight(.semibold))
                        Spacer()
                        Button("Позже") { dismiss() }.buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary).keyboardShortcut(.cancelAction)
                    }
                    Text("Проверьте, правильно ли я понял. Текст и время можно поправить.")
                        .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(asked) { ReminderQuestion(reminder: $0) }
            }
            .padding(24)
            .animation(Theme.motion, value: asked.count)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.paper.ignoresSafeArea())
        .onChange(of: asked.isEmpty) { _, empty in if empty { dismiss() } }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(width: 480, height: 420)
        #endif
    }
}

struct ReminderQuestion: View {
    var reminder: Reminder
    @Environment(AppModel.self) private var app
    @State private var text: String
    @State private var at: Date

    init(reminder: Reminder) {
        self.reminder = reminder
        _text = State(initialValue: reminder.text)
        _at = State(initialValue: reminder.at)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                PlayReminder(reminder: reminder)
                VStack(alignment: .leading, spacing: 4) {
                    if !reminder.who.isEmpty { Text(reminder.who).font(.caption).foregroundStyle(.secondary) }
                    TextField("О чём напомнить", text: $text, axis: .vertical).textFieldStyle(.plain).font(.reading.weight(.medium)).lineLimit(1...4)
                    if TaskReader.same(reminder.quote, trimmed) == false {
                        Text("«\(PromiseFinder.tidy(reminder.quote))»").font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
            }
            DatePicker("Когда", selection: $at, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                .environment(\.locale, LibraryIndex.locale)
                .font(.subheadline)
            HStack(spacing: 10) {
                Button("Не нужно") { withAnimation(Theme.motion) { app.reminders.decline(reminder) } }.buttonStyle(.bordered)
                Spacer()
                Button("Да, напомнить") {
                    PixelStage.shared.show(.check)
                    withAnimation(Theme.motion) { app.reminders.agree(reminder, text: trimmed, at: at) }
                    app.toast = loc("Напомню \(ReminderRow.when(at))")
                }
                .buttonStyle(.ink)
                .disabled(trimmed.isEmpty || at <= .now)
            }
        }
        .glassCard()
    }
}

/// What a tap on a notification opens: what it is about, said aloud at once.
struct ReminderSheet: View {
    var reminder: Reminder
    @Environment(AppModel.self) private var app
    @Environment(AudioPlayer.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let on = player.clipID == reminder.id
        let rec = app.recording(reminder.recording)
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                if !reminder.who.isEmpty { Text(reminder.who).font(.subheadline).foregroundStyle(.secondary) }
                Text(reminder.text).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Text(rec?.title ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                if rec?.hasAudio == true, reminder.start != nil {
                    Button { on ? player.pause() : player.play(reminder, of: rec) } label: {
                        Label(on ? "Остановить" : "Послушать", systemImage: on ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(.bordered)
                }
                Spacer()
                Button("Выполнено") { app.reminders.finish(reminder); dismiss() }.buttonStyle(.ink)
            }
            HStack(spacing: 18) {
                Button("Через час") { later(.now.addingTimeInterval(3600)) }
                Button("Завтра") { later(Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now) }
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .buttonStyle(.plain)
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.paper.ignoresSafeArea())
        .onAppear { if !app.showRecorder { player.play(reminder, of: rec) } }
        .onDisappear { if player.clipID == reminder.id { player.pause() } }
        #if os(iOS)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        #else
        .frame(width: 460, height: 280)
        #endif
    }

    private func later(_ at: Date) {
        app.reminders.agree(reminder, text: reminder.text, at: at)
        app.toast = loc("Напомню \(ReminderRow.when(at))")
        dismiss()
    }
}

extension AudioPlayer {
    func play(_ r: Reminder, of rec: Recording?) {
        guard let rec, rec.hasAudio, let start = r.start else { return }
        playClip(rec.audioURL, id: r.id, from: start, to: r.end ?? start + 8)
    }
}

struct PlayReminder: View {
    var reminder: Reminder
    @Environment(AppModel.self) private var app
    @Environment(AudioPlayer.self) private var player

    var body: some View {
        if let rec = app.recording(reminder.recording), rec.hasAudio, reminder.start != nil {
            let on = player.clipID == reminder.id
            Button { on ? player.pause() : player.play(reminder, of: rec) } label: {
                Image(systemName: on ? "stop.fill" : "play.fill").font(.system(size: 10))
            }
            .buttonStyle(RingButtonStyle(size: 30))
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            .accessibilityLabel(on ? "Остановить" : "Послушать")
        }
    }
}

/// "Есть о чём напомнить": stays until answered, for everyone who was busy when the sheet wanted to come.
struct ReminderInvitation: View {
    /// nil on the page with all recordings.
    var recording: UUID?
    @Environment(AppModel.self) private var app

    var body: some View {
        let asked = app.reminders.isOn ? ReminderStore.shared.asked(for: recording) : []
        if let first = asked.first {
            Button { app.reminders.asking = .init(id: first.recording) } label: {
                HStack(spacing: 14) {
                    Image(systemName: "bell").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Напомнить?").font(.headline)
                        Text(asked.count == 1 ? first.text : loc("\(first.text) и ещё \(asked.count - 1)")).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .glassCard(padding: 16)
            }
            .buttonStyle(.plain)
        }
    }
}

/// A reminder that was agreed to; it can be taken back.
struct ReminderRow: View {
    var reminder: Reminder
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "bell").font(.subheadline).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(reminder.text).fixedSize(horizontal: false, vertical: true)
                Text(Self.when(reminder.at).capitalizedFirst).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { withAnimation(Theme.motion) { app.reminders.decline(reminder) } } label: { Image(systemName: "xmark").font(.caption).frame(width: 30, height: 30).contentShape(.rect) }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Отменить напоминание")
        }
        .padding(.vertical, 8)
    }

    /// "сегодня в 19:00", "завтра в 9:00", "26 дек. в 9:00".
    static func when(_ d: Date) -> String {
        let day = switch DueDate.days(d) {
        case 0: loc("сегодня")
        case 1: loc("завтра")
        default: d.formatted(.dateTime.day().month(.abbreviated).locale(LibraryIndex.locale))
        }
        return loc("\(day) в \(d.formatted(.dateTime.hour().minute().locale(LibraryIndex.locale)))")
    }
}

/// Everything agreed to, soonest first.
struct RemindersView: View {
    var body: some View {
        let all = ReminderStore.shared.upcoming()
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if all.isEmpty { CatNotice("Напоминаний нет", description: Text("Murmeow предложит их, когда услышит о делах со сроком")).padding(.top, 60) }
                ForEach(all) { r in
                    ReminderRow(reminder: r)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
            }
            .padding(28)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background { AuroraBackground() }
        .navigationTitle("Напоминания")
    }
}
