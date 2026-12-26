import AppIntents
import SwiftUI
import WidgetKit

@main
struct MurmurWidgets: WidgetBundle {
    var body: some Widget {
        RecordWidget()
        PlayerWidget()
        RecentWidget()
        DueWidget()
        RecordControl()
        RecordingLive()
    }
}

// MARK: - Data

struct SnapshotEntry: TimelineEntry {
    var date: Date
    var snapshot: WidgetSnapshot
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: .now, snapshot: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let s = WidgetSnapshot.load()
        completion(SnapshotEntry(date: .now, snapshot: context.isPreview && s.recent.isEmpty ? .sample : s))
    }

    /// The app asks for a new timeline when something changes. What changes by itself is the day
    /// ("вчера", "завтра"), a reminder whose time has come and a recording that has played to its end.
    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let s = WidgetSnapshot.load(), now = Date.now, cal = Calendar.current
        var dates = [now] + (1...3).compactMap { cal.date(byAdding: .day, value: $0, to: cal.startOfDay(for: now)) }
        dates += s.due.filter(\.hasTime).compactMap(\.date).filter { $0 > now }
        if let p = s.playback, p.isPlaying, p.span.upperBound > now { dates.append(p.span.upperBound) }
        completion(Timeline(entries: Set(dates).sorted().map { SnapshotEntry(date: $0, snapshot: s) }, policy: .atEnd))
    }
}

extension WidgetSnapshot {
    /// For the widget gallery.
    static var sample: WidgetSnapshot {
        let a = UUID(), b = UUID(), c = UUID()
        return WidgetSnapshot(
            recent: [
                Item(id: a, title: loc("Планы на неделю"), summary: loc("Что успеть до пятницы и кому позвонить"), date: .now, duration: 94, hasAudio: true),
                Item(id: b, title: loc("Идея для отпуска"), summary: loc("Поехать на поезде и взять велосипеды"), date: .now.addingTimeInterval(-86_400), duration: 212, hasAudio: true),
                Item(id: c, title: loc("Разговор с Мариной"), summary: loc("Смета, сроки и новый подрядчик"), date: .now.addingTimeInterval(-3 * 86_400), duration: 341, hasAudio: true),
            ],
            due: [
                Due(id: a, recording: a, who: loc("Вы → Марина"), text: loc("Скинуть смету"), date: .now.addingTimeInterval(86_400), hasTime: false),
                Due(id: b, recording: b, who: "", text: loc("Купить билеты"), date: .now.addingTimeInterval(3 * 86_400), hasTime: false),
            ],
            playback: Playback(recording: a, title: loc("Планы на неделю"), isPlaying: false, position: 31, duration: 94, rate: 1, at: .now))
    }
}

enum Words {
    static let locale = UILanguage.locale

    static func length(_ t: Double) -> String {
        let s = max(0, Int(t))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func days(_ d: Date, from now: Date) -> Int {
        let c = Calendar.current
        return c.dateComponents([.day], from: c.startOfDay(for: now), to: c.startOfDay(for: d)).day ?? 0
    }

    static func day(_ d: Date, now: Date) -> String {
        switch days(d, from: now) {
        case 0: loc("сегодня")
        case -1: loc("вчера")
        case 1: loc("завтра")
        default: d.formatted(.dateTime.day().month(.abbreviated).locale(locale))
        }
    }

    static func due(_ x: WidgetSnapshot.Due, now: Date) -> String {
        guard let d = x.date else { return loc("без срока") }
        if x.hasTime { return day(d, now: now) + ", " + d.formatted(.dateTime.hour().minute().locale(locale)) }
        return days(d, from: now) < 0 ? loc("просрочено") : day(d, now: now)
    }
}

// MARK: - Record

struct RecordWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "record", provider: SnapshotProvider()) { _ in RecordView() }
            .configurationDisplayName("Записать")
            .description("Одно нажатие, и запись идёт.")
            .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

private struct RecordView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if family == .accessoryCircular {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "mic.fill").font(.title2)
                }
            } else {
                VStack(alignment: .leading) {
                    HStack(alignment: .top) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(.background)
                            .frame(width: 58, height: 58)
                            .background(.primary, in: PixelRect.round)
                        Spacer()
                        PixelDrawing(rows: CatPose().head).frame(width: 42)
                    }
                    Spacer()
                    Text("Записать").font(.headline)
                    Text("Murmeow").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Записать голос")
        .widgetURL(WidgetLink.record)
        .containerBackground(.background, for: .widget)
    }
}

struct RecordControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "record.control") {
            ControlWidgetButton(action: StartRecordingIntent()) { Label("Записать", systemImage: "mic.fill") }
        }
        .displayName("Записать")
        .description("Открывает Murmeow и начинает запись.")
    }
}

// MARK: - Player

struct PlayerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "player", provider: SnapshotProvider()) { PlayerView(entry: $0) }
            .configurationDisplayName("Плеер")
            .description("Слушайте запись, не открывая приложение.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct PlayerView: View {
    var entry: SnapshotEntry

    /// What was listened to last, otherwise the newest recording with a sound.
    private var current: WidgetSnapshot.Playback? {
        if var p = entry.snapshot.playback {
            if p.isPlaying, entry.date >= p.span.upperBound { p.isPlaying = false; p.position = 0 }
            return p
        }
        return entry.snapshot.recent.first(where: \.hasAudio).map {
            .init(recording: $0.id, title: $0.title, isPlaying: false, position: 0, duration: $0.duration, rate: 1, at: entry.date)
        }
    }

    var body: some View {
        Group {
            if let p = current {
                VStack(alignment: .leading, spacing: 8) {
                    Text(p.title).font(.headline).lineLimit(2).privacySensitive()
                    Spacer(minLength: 0)
                    HStack(spacing: 12) {
                        Button(intent: TogglePlaybackIntent(recording: p.recording)) {
                            Image(systemName: p.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.background)
                                .frame(width: 44, height: 44)
                                .background(.primary, in: PixelRect.round)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(p.isPlaying ? "Пауза" : "Воспроизвести")
                        Text(p.position > 0 && !p.isPlaying ? loc("\(Words.length(p.position)) из \(Words.length(p.duration))") : Words.length(p.duration))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if p.isPlaying {
                        ProgressView(timerInterval: p.span, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                    } else {
                        ProgressView(value: min(1, p.position / max(p.duration, 1)))
                    }
                }
                .tint(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .widgetURL(WidgetLink.recording(p.recording))
            } else {
                Nothing(text: loc("Здесь появится ваша запись"))
            }
        }
        .containerBackground(.background, for: .widget)
    }
}

// MARK: - Recent

struct RecentWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "recent", provider: SnapshotProvider()) { RecentView(entry: $0) }
            .configurationDisplayName("Последние записи")
            .description("Свежие записи и о чём они.")
            .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct RecentView: View {
    var entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let large = family == .systemLarge
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Heading(text: loc("Записи"))
                Spacer()
                Link(destination: WidgetLink.record) {
                    Image(systemName: "mic.fill").font(.system(size: 13))
                        .foregroundStyle(.background)
                        .frame(width: 30, height: 30)
                        .background(.primary, in: PixelRect.round)
                }
                .accessibilityLabel("Записать голос")
            }
            if entry.snapshot.recent.isEmpty {
                Nothing(text: loc("Записей пока нет"))
            } else {
                ForEach(Array(entry.snapshot.recent.prefix(large ? 5 : 2))) { r in
                    Link(destination: WidgetLink.recording(r.id)) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(r.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(Words.day(r.date, now: entry.date) + (r.hasAudio ? " · " + Words.length(r.duration) : ""))
                                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                            }
                            if large, !r.summary.isEmpty {
                                Text(r.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .privacySensitive()
                        // Two recordings are not spread over the whole large widget.
                        .frame(maxHeight: large ? 60 : .infinity)
                    }
                }
                if large { Spacer(minLength: 0) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(.background, for: .widget)
    }
}

// MARK: - Reminders and promises

struct DueWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "due", provider: SnapshotProvider()) { DueView(entry: $0) }
            .configurationDisplayName("Не забыть")
            .description("Ближайшие напоминания и обещания из записей.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

private struct DueView: View {
    var entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    /// A reminder is over once its time has come.
    private var items: [WidgetSnapshot.Due] {
        entry.snapshot.due.filter { !$0.hasTime || ($0.date ?? .distantFuture) > entry.date }
    }

    var body: some View {
        let items = items
        Group {
            if family == .accessoryRectangular {
                VStack(alignment: .leading) {
                    if let x = items.first {
                        Text(Words.due(x, now: entry.date)).font(.caption).foregroundStyle(.secondary)
                        Text(x.text).font(.headline).lineLimit(2).privacySensitive()
                    } else {
                        Text("Ничего не горит").font(.headline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: family == .systemSmall ? 5 : 8) {
                    Heading(text: loc("Не забыть"))
                    if items.isEmpty {
                        Nothing(text: loc("Ничего не горит"))
                    } else {
                        // The nearest one is told in full, the next one gets the room that is left.
                        ViewThatFits(in: .vertical) {
                            list(items, 2, 2)
                            list(items, 2, 1)
                            list(items, 1, 1)
                        }
                        // No spacer: it would take half of the room before the choice is made.
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .widgetURL(items.first.map { WidgetLink.recording($0.recording) })
        .containerBackground(.background, for: .widget)
    }

    private func list(_ items: [WidgetSnapshot.Due], _ first: Int, _ second: Int) -> some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 5 : 8) {
            ForEach(Array(items.prefix(2).enumerated()), id: \.element.id) { i, x in
                Link(destination: WidgetLink.recording(x.recording)) { row(x, lines: i == 0 ? first : second) }
            }
        }
    }

    private func row(_ x: WidgetSnapshot.Due, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(x.text).font(.subheadline.weight(.medium)).lineLimit(lines).fixedSize(horizontal: false, vertical: true).privacySensitive()
            Text([Words.due(x, now: entry.date), family == .systemSmall ? "" : x.who].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1).privacySensitive()
        }
    }
}

// MARK: - Parts

private struct Heading: View {
    var text: String
    var body: some View {
        Text(text).font(.system(.caption2, design: .monospaced, weight: .semibold)).tracking(0.6).textCase(.uppercase).foregroundStyle(.secondary)
    }
}

private struct Nothing: View {
    var text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PixelDrawing(rows: CatPose.asleep()).frame(width: 44)
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
