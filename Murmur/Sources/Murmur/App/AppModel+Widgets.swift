import Foundation
import SwiftData
#if os(iOS)
import UIKit
import WidgetKit
#endif

/// The way out of the app: background playback, widgets and the links they open.
extension AppModel {
    /// A recording opened from the mini player or a widget.
    struct Opened: Identifiable, Equatable { var id: UUID }

    func connectPlayer() {
        player.titleOf = { [weak self] in self?.recording($0)?.title }
        // Playing would take the microphone away from a recording under way.
        player.isBlocked = { [weak self] in self?.recorder.state != .idle }
        player.onChange = { [weak self] in self?.refreshWidgetPlayback() }
        #if os(iOS)
        WidgetActions.togglePlayback = { [weak self] in self?.togglePlayback($0) }
        WidgetActions.record = { [weak self] in self?.openRecorder() }
        WidgetActions.toggleRecording = { [weak self] in
            guard let r = self?.recorder else { return }
            switch r.state { case .recording: r.pause(); case .paused: r.resume(); case .idle: break }
        }
        LiveRecording.clear()
        let live = LiveRecording()
        recorder.onState = { live.show($0, elapsed: $1) }
        // Swiped away while playing: the sound ends with the app, the place is kept for the widget.
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.player.isPlaying == true { self?.player.pause() } }
        }
        #endif
    }

    func open(_ url: URL) {
        if url == WidgetLink.record {
            openRecorder()
        } else if let id = WidgetLink.recordingID(url) {
            openRecording(id)
        }
    }

    func openRecording(_ id: UUID) {
        guard !showRecorder, shownRecordings.last != id else { return }
        guard recording(id) != nil else { toast = loc("Этой записи больше нет"); return }
        openedRecording = Opened(id: id)
    }

    private func openRecorder() {
        guard !showRecorder else { return }
        // Only one thing can cover the screen at a time.
        let wait = openedRecording != nil
        openedRecording = nil
        Task {
            if wait { try? await Task.sleep(for: .milliseconds(700)) }
            showRecorder = true
        }
    }

    #if os(iOS)
    private func togglePlayback(_ id: UUID?) {
        guard let rec = (id ?? player.recordingID).flatMap(recording), rec.hasAudio else { return }
        // The app may have been closed since: go on from where the widget says it stopped.
        if player.recordingID != rec.id, let p = widgetSnapshot.playback, p.recording == rec.id, !p.isPlaying, p.position > 0 {
            player.seek(in: rec.audioURL, to: p.position, autoplay: true)
        } else {
            player.toggle(rec.audioURL)
        }
    }

    #endif

    // MARK: What widgets show

    /// Safe to call often: widgets are redrawn only when something in them has changed.
    func refreshWidgets() {
        #if os(iOS)
        let d = FetchDescriptor<Recording>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        let all = (try? context.fetch(d)) ?? []
        var s = widgetSnapshot
        s.recent = all.mainLine.prefix(6).map {
            .init(id: $0.id, title: $0.title, summary: $0.analysis?.tldr ?? "", date: $0.createdAt, duration: $0.duration, hasAudio: $0.hasAudio)
        }
        let reminders = ReminderStore.shared.upcoming()
        var due = reminders.map { WidgetSnapshot.Due(id: $0.id, recording: $0.recording, who: $0.who, text: $0.text, date: $0.at, hasTime: true) }
        if Blocks.shared.tasks {
            let covered = Set(reminders.compactMap(\.promise))
            for r in all {
                due += r.openPromises.filter { !covered.contains($0.id) }.map { .init(id: $0.id, recording: r.id, who: $0.who, text: $0.text, date: $0.due, hasTime: false) }
            }
        }
        s.due = Array(due.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }.prefix(8))
        s.playback = playbackState(old: s.playback)
        publish(s)
        #endif
    }

    private func refreshWidgetPlayback() {
        #if os(iOS)
        var s = widgetSnapshot
        s.playback = playbackState(old: s.playback)
        publish(s)
        #endif
    }

    #if os(iOS)
    private func playbackState(old: WidgetSnapshot.Playback?) -> WidgetSnapshot.Playback? {
        // A short clip is not what the user is listening to.
        guard player.clipID == nil, let id = player.recordingID, let rec = recording(id) else {
            // Nothing is playing any more, but it can be started again from the widget.
            guard var old, let rec = recording(old.recording) else { return nil }
            old.title = rec.title
            if old.isPlaying { old.isPlaying = false; old.position = 0 }
            return old
        }
        // Opening a recording is not listening to it.
        if !player.isPlaying, player.currentTime == 0, old?.recording != id { return old }
        let new = WidgetSnapshot.Playback(recording: id, title: rec.title, isPlaying: player.isPlaying, position: player.currentTime,
                                          duration: player.duration, rate: Double(player.rate), at: .now)
        // The same line of time drawn from a later moment is no change.
        if let old, old.recording == id, old.title == new.title, old.rate == new.rate, old.isPlaying == new.isPlaying,
           new.isPlaying ? abs(old.span.lowerBound.timeIntervalSince(new.span.lowerBound)) < 1 : abs(old.position - new.position) < 0.5 { return old }
        return new
    }

    private func publish(_ s: WidgetSnapshot) {
        guard s != widgetSnapshot else { return }
        widgetSnapshot = s
        s.save()
        WidgetCenter.shared.reloadAllTimelines()
    }
    #endif
}
