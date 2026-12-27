#if DEBUG && os(macOS)
import AVFoundation
import SwiftData
import SwiftUI
import UserNotifications

/// `Murmur -MurmurReminders <folder with voice.m4a>` checks what is asked about and that nothing is scheduled without a
/// yes. Only in a copy with a home and a bundle identifier of its own, and not in a temporary folder: the system
/// refuses notifications there.
@MainActor
enum ReminderBench {
    static func runIfAsked(_ app: AppModel) async {
        guard let dir = UserDefaults.standard.string(forKey: "MurmurReminders"),
              ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil, Bundle.main.bundleIdentifier != "app.murmeow.voice" else { return }
        func check(_ what: String, _ ok: Bool) { print("[Murmur]", ok ? "ok  " : "FAIL", what) }
        let cal = LibraryIndex.calendar, today = cal.startOfDay(for: .now)
        func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: cal.date(byAdding: .day, value: day, to: today)!)! }

        // What is worth asking about.
        func found(_ text: String, now: Date? = nil, speaker: Speaker? = .me) -> [Reminder] {
            let now = now ?? at(0, 12)
            return ReminderFinder.find(recording: UUID(), transcript: .init(engineName: "", modelID: "", language: "ru", segments: [.init(start: 0, end: 5, text: text)]), promises: [], tasks: [], speaker: speaker, said: now, minutes: 540, now: now)
        }
        check("asked for, with a day", found("Напомни завтра купить молоко.").map(\.at) == [at(1, 9)])
        check("asked for, with an hour", found("Не забыть завтра в 7 вечера забрать торт.").map(\.at) == [at(1, 19)])
        check("asked for, without a day: tomorrow", found("Напомни мне полить цветы.").map(\.at) == [at(1, 9)])
        check("today, too late for nine: evening", found("Напомни сегодня позвонить маме.").map(\.at) == [at(0, 19)])
        check("today after seven: in an hour", found("Напомни сегодня позвонить маме.", now: at(0, 20)).map(\.at) == [at(0, 21)])
        check("told about the past: nothing", found("Он мне вчера напомнил про отпуск.").isEmpty)
        check("just talk: nothing", found("Завтра будет хорошая погода.").isEmpty)
        check("nobody knows who speaks: nothing", found("Напомни мне завтра.", speaker: nil).isEmpty)
        for (s, m) in [("в 15:30", 930), ("в 7 вечера", 1140), ("в 10 часов", 600), ("в 9 утра", 540), ("в 5 раз", nil), ("в 2024 году", nil)] as [(String, Int?)] { check("hour of «\(s)»", ReminderFinder.time(in: s) == m) }
        let task = ReminderFinder.find(recording: UUID(), transcript: nil, promises: [], tasks: [.init(task: "Записаться к врачу", quote: "В пятницу надо записаться к врачу.", start: 3), .init(task: "Купить лампу", quote: "Надо купить лампу.", start: 5)], speaker: .me, said: .now, minutes: 540)
        check("a task with a day, not one without", task.map(\.text) == ["Записаться к врачу"])

        // The whole way: a recording, the question, the answer.
        let rec = Recording(title: "Про смету", duration: 9, source: .recorded)
        try? FileManager.default.copyItem(atPath: dir + "/voice.m4a", toPath: rec.audioURL.path)
        rec.transcript = Transcript(engineName: "", modelID: "", language: "ru", segments: [
            .init(start: 0, end: 3, text: "Сегодня говорили про ремонт."), .init(start: 3, end: 6, text: "Я завтра пришлю Марине смету."), .init(start: 6, end: 9, text: "Напомни завтра в 7 вечера купить молоко.")])
        // In a note of one's own it is a promise when it is made to somebody known.
        rec.analysis = RecordingAnalysis(title: "", tldr: "", summary: [], sentiment: .init(score: 0, label: "", emotions: []), importance: 5, people: [], keyMoments: [], actionItems: [], tags: [], perspectives: [],
                                         entitiesStore: [.init(kind: .person, name: "Марина", detail: "")], followUpsStore: [], modelName: "", language: "ru")
        app.context.insert(rec)
        app.findPromises(in: rec)
        let center = UNUserNotificationCenter.current(), store = ReminderStore.shared
        do { _ = try await center.requestAuthorization(options: [.alert, .sound, .provisional]) } catch { print("[Murmur] no notifications here:", error) }
        func pending() async -> [UNNotificationRequest] {
            app.reminders.sync()
            try? await Task.sleep(for: .seconds(1.5))
            return await center.pendingNotificationRequests()
        }
        app.settled(rec)
        try? await Task.sleep(for: .seconds(1))
        let asked = store.asked(for: rec.id)
        for r in asked { print("[Murmur] asked:", r.who, "|", r.text, "|", ReminderRow.when(r.at)) }
        check("two questions, and they are on the screen", asked.count == 2 && app.reminders.asking?.id == rec.id)
        check("nothing is scheduled before a yes", await pending().isEmpty)
        ViewBench.shoot(app, ReminderAskSheet(recording: rec.id), dir + "/ask.png", 480, 620)
        app.reminders.asking = nil
        guard asked.count == 2 else { exit(1) }

        app.reminders.agree(asked[0], text: "Отправить Марине смету", at: at(2, 11))
        app.reminders.decline(asked[1])
        let on = await pending()
        check("only what was agreed to, as corrected", on.count == 1 && on.first?.content.body == "Отправить Марине смету" && (on.first?.trigger as? UNCalendarNotificationTrigger)?.dateComponents.hour == 11)
        check("with the voice", on.first?.content.attachments.count == 1)
        app.reminders.look(in: rec)
        check("not asked twice", store.asked(for: rec.id).isEmpty)
        ViewBench.shoot(app, ReminderSheet(reminder: store[asked[0].id]!), dir + "/sheet.png", 460, 280)
        app.player.stop()
        app.reminders.handle("listen", reminder: asked[0].id.uuidString)
        check("a tap opens it", app.reminders.opened?.id == asked[0].id)
        app.reminders.opened = nil
        app.reminders.handle("done", reminder: asked[0].id.uuidString)
        check("done: the promise too, nothing scheduled", await pending().isEmpty && rec.promises.first.map { rec.state($0).done } == true)
        app.reminders.handle("listen", reminder: UUID().uuidString)
        check("a missing one is said to be gone", app.reminders.opened == nil && app.toast != nil)
        app.delete(rec)
        check("goes with its recording", store.items.isEmpty)
        center.removeAllPendingNotificationRequests()
        print("[Murmur] finished")
        exit(0)
    }
}
#endif
