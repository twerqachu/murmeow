import AVFoundation
import Observation
import SwiftData
import SwiftUI
import UserNotifications

/// Asks whether something in a recording is worth a reminder and, once the user agrees, schedules it. The
/// notification carries the very seconds it was said in, and a tap plays them. Everything stays on the device.
@MainActor
@Observable
final class Reminders: NSObject {
    /// The recording whose reminders are being asked about.
    struct Ask: Identifiable, Equatable { var id: UUID }

    nonisolated static let prefix = "reminder."
    /// iOS keeps 64 and silently drops the rest.
    nonisolated static let limit = 50
    private static let onKey = "reminders.on", minutesKey = "reminders.minutes"
    private static let category = "reminder", listen = "listen", done = "done"

    /// Whether to ask at all. What has been agreed to is kept either way.
    var isOn: Bool { didSet { UserDefaults.standard.set(isOn, forKey: Self.onKey) } }
    /// The usual time, in minutes from midnight.
    var minutes: Int { didSet { UserDefaults.standard.set(minutes, forKey: Self.minutesKey) } }
    /// The user said no to the system, so nothing will be shown.
    private(set) var isDenied = false
    var asking: Ask?
    /// The reminder whose notification was tapped.
    var opened: Reminder?

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var task: Task<Void, Never>?
    private var store: ReminderStore { .shared }

    override init() {
        let d = UserDefaults.standard
        isOn = d.object(forKey: Self.onKey) as? Bool ?? true
        minutes = d.object(forKey: Self.minutesKey) as? Int ?? 9 * 60
        super.init()
    }

    /// Has to happen before the app finishes launching, or the tap that opened it is lost.
    func start(_ app: AppModel) {
        self.app = app
        guard Self.isAllowedHere else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [
            UNNotificationAction(identifier: Self.listen, title: loc("Послушать"), options: .foreground),
            UNNotificationAction(identifier: Self.done, title: loc("Выполнено")),
        ], intentIdentifiers: [])])
    }

    /// A test copy with a home of its own shares notifications with the real app and would wipe them.
    private static var isAllowedHere: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == nil || Bundle.main.bundleIdentifier != "app.murmeow.voice"
        #else
        true
        #endif
    }

    // MARK: Asking

    /// The text has been read: is there anything to remind of?
    func look(in rec: Recording) {
        guard isOn, rec.replyTo?.kind != .memory else { return }
        let promises = rec.openPromises
        store.offer(ReminderFinder.find(recording: rec.id, transcript: rec.transcript, promises: promises, tasks: rec.analysis?.taskQuotes ?? [],
                                        speaker: rec.speaker, said: rec.createdAt, minutes: minutes), for: rec.id)
        guard !store.asked(for: rec.id).isEmpty else { return }
        let id = rec.id
        Task {
            // Another sheet may just be going away.
            try? await Task.sleep(for: .milliseconds(700))
            // Whoever is busy finds the question in the list of recordings and in the recording itself.
            if let app, !app.isBusyWithSheet, !store.asked(for: id).isEmpty { asking = Ask(id: id) }
        }
    }

    /// The user wants to be reminded of a promise that was not asked about.
    func ask(about p: Promise, in rec: Recording) {
        if !store.items.contains(where: { $0.promise == p.id && $0.status == .asked && $0.at > .now }) {
            let day = max(p.due ?? .distantPast, Calendar.current.date(byAdding: .day, value: DueDate.days(p.due ?? .distantPast) == 0 ? 0 : 1, to: Calendar.current.startOfDay(for: .now))!)
            store.save(Reminder(recording: rec.id, promise: p.id, who: p.who, text: p.text, quote: p.quote, start: p.start, end: p.end,
                                at: ReminderFinder.moment(day, p.quote, minutes: minutes)))
        }
        asking = Ask(id: rec.id)
    }

    /// Understood correctly, or put right by the user.
    func agree(_ r: Reminder, text: String, at: Date) {
        var r = r
        r.text = text
        r.at = at
        r.status = .on
        store.save(r)
        sync()
    }

    func decline(_ r: Reminder) {
        store.setStatus(.declined, of: r.id)
        sync()
    }

    func finish(_ r: Reminder) {
        store.setStatus(.done, of: r.id)
        if let p = r.promise, let rec = app?.recording(r.recording), let promise = rec.promises.first(where: { $0.id == p }), !rec.state(promise).done {
            withAnimation(Theme.motion) { rec.updateState(promise) { $0.done = true } }
            FeedbackLog.log(.promise, promise.text, .done, recording: rec)
            try? app?.context.save()
        } else {
            PixelStage.shared.show(.check)
        }
        sync()
    }

    // MARK: Scheduling

    /// Brings the scheduled notifications in line with what was agreed to. Safe to call often.
    func sync() {
        guard Self.isAllowedHere else { return }
        let before = task
        before?.cancel()
        task = Task {
            // One at a time: two of them would add what the other has just removed.
            await before?.value
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await update()
        }
    }

    private func update() async {
        guard let app else { return }
        let center = UNUserNotificationCenter.current()
        // A promise closed or turned down elsewhere needs no reminder.
        for r in store.items where r.status == .on || r.status == .asked {
            guard let p = r.promise, let rec = app.recording(r.recording), let promise = rec.promises.first(where: { $0.id == p }) else { continue }
            let s = rec.state(promise)
            if s.done { store.setStatus(.done, of: r.id) } else if s.rating == -1 { store.setStatus(.declined, of: r.id) }
        }
        var plan = Array(store.upcoming().prefix(Self.limit))

        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined, !plan.isEmpty {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            status = await center.notificationSettings().authorizationStatus
        }
        // Undecided even after asking: the system refuses this copy of the app altogether.
        isDenied = status == .denied || status == .notDetermined && !plan.isEmpty
        if status == .denied || status == .notDetermined { plan = [] }

        let live = Set(store.items.filter { $0.status == .on }.map { Self.prefix + $0.id.uuidString })
        let delivered = await center.deliveredNotifications().map(\.request.identifier).filter { !live.contains($0) }
        center.removeDeliveredNotifications(withIdentifiers: delivered)
        let pending = await center.pendingNotificationRequests()
        let wanted = Dictionary(plan.map { (Self.prefix + $0.id.uuidString, $0) }, uniquingKeysWith: { a, _ in a })
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { wanted[$0] == nil })
        let ready = Set(pending.compactMap { r in wanted[r.identifier].flatMap { Self.key($0) == r.content.userInfo["key"] as? String ? r.identifier : nil } })
        for (id, r) in wanted where !ready.contains(id) {
            if Task.isCancelled { return }
            let rec = app.recording(r.recording)
            do { try await center.add(await Self.request(r, id: id, audio: rec?.hasAudio == true ? rec?.audioURL : nil)) } catch { print("[Murmur] reminder failed:", error) }
        }
    }

    /// Changes when the notification would look or sound different.
    private static func key(_ r: Reminder) -> String { "\(Int(r.at.timeIntervalSince1970))|\(r.who)|\(r.text)|\(r.start ?? -1)" }

    private static func request(_ r: Reminder, id: String, audio: URL?) async -> UNNotificationRequest {
        let c = UNMutableNotificationContent()
        c.title = r.who.isEmpty ? loc("Напоминание") : r.who
        c.body = r.text
        c.sound = .default
        c.categoryIdentifier = category
        c.threadIdentifier = category
        c.userInfo = ["key": key(r), "reminder": r.id.uuidString]
        // Without the voice the words are still worth showing.
        if let clip = await clip(r, audio: audio), let voice = try? UNNotificationAttachment(identifier: "voice", url: clip) { c.attachments = [voice] }
        let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: r.at)
        return UNNotificationRequest(identifier: id, content: c, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
    }

    /// The seconds it was said in as a file of their own; the system takes it away with the notification.
    static func clip(_ r: Reminder, audio: URL?) async -> URL? {
        guard let audio, let start = r.start, FileManager.default.fileExists(atPath: audio.path) else { return nil }
        let end = r.end ?? start + 8
        let url = FileStore.tempDir.appending(path: "reminder-\(UUID().uuidString).m4a")
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: audio), presetName: AVAssetExportPresetAppleM4A) else { return nil }
        export.timeRange = CMTimeRange(start: CMTime(seconds: max(0, start - 0.2), preferredTimescale: 600), end: CMTime(seconds: end + 0.4, preferredTimescale: 600))
        do { try await export.export(to: url, as: .m4a) } catch {
            print("[Murmur] no clip for a reminder:", error)
            return nil
        }
        return url
    }

    // MARK: Answers

    func handle(_ action: String, reminder: String) {
        guard let app, let r = UUID(uuidString: reminder).flatMap({ store[$0] }), app.recording(r.recording) != nil else {
            app?.toast = loc("Этой записи больше нет")
            return
        }
        if action == Self.done { finish(r) } else { opened = r }
    }
}

extension Reminders: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        Task { @MainActor in
            // The sound would end up in the recording.
            completionHandler(app?.showRecorder == true ? [.list] : [.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["reminder"] as? String ?? "", action = response.actionIdentifier
        Task { @MainActor in
            handle(action, reminder: id)
            completionHandler()
        }
    }
}
