import AVFoundation
import Foundation
import MediaPlayer
import Observation

/// Plays one recording at a time and keeps playing when its page, the window or the app is left. The system's
/// player (Lock Screen, Control Center, headphones) controls it from there.
@MainActor
@Observable
final class AudioPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var isPlaying = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var loadedURL: URL?
    /// The short piece being played from outside the player, e.g. a promise.
    private(set) var clipID: UUID?
    private var clipEnd: TimeInterval?
    /// Stays as it was left, for every recording and after a restart.
    var rate: Float = AudioPlayer.savedRate {
        didSet { player?.rate = rate; UserDefaults.standard.set(rate, forKey: Prefs.playbackRate); changed() }
    }

    /// Filled in by the app.
    @ObservationIgnored var titleOf: ((UUID) -> String?)?
    @ObservationIgnored var isBlocked: () -> Bool = { false }
    /// Started, stopped, moved or changed speed.
    @ObservationIgnored var onChange: (() -> Void)?

    private var player: AVAudioPlayer?
    private var timer: Timer?
    /// Stopped by a call or another app, not by the user.
    @ObservationIgnored private var interrupted = false
    /// The sound was taken from other apps and has not been given back.
    @ObservationIgnored private var holdsSession = false

    /// Recordings/<uuid>/audio.m4a
    var recordingID: UUID? { loadedURL.flatMap { UUID(uuidString: $0.deletingLastPathComponent().lastPathComponent) } }
    /// Something the user started and has not finished, so there has to be a way to stop or resume it.
    var isUnderWay: Bool { loadedURL != nil && clipID == nil && isStarted }
    /// Apart from `currentTime`, so that whoever asks is not updated twenty times a second.
    private var isStarted = false

    override init() {
        super.init()
        listenToRemote()
        #if os(iOS)
        listenToSession()
        #endif
    }

    func load(_ url: URL) {
        guard loadedURL != url else { return }
        stop()
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.enableRate = true
            p.rate = rate
            p.delegate = self
            // No prepareToPlay(): it takes the sound from other apps, and opening a page is not yet listening.
            player = p
            duration = p.duration
            currentTime = 0
            loadedURL = url
        } catch {
            loadedURL = nil
        }
    }

    /// Gets a recording ready without cutting off the one that is playing or paused halfway.
    func prepare(_ url: URL) {
        if !isUnderWay && !isPlaying { load(url) }
    }

    /// Plays only the given seconds of a file.
    func playClip(_ url: URL, id: UUID, from: TimeInterval, to: TimeInterval) {
        load(url)
        guard loadedURL == url else { return }
        seek(to: from - 0.2)
        // Set first, so that nobody outside takes the clip for a whole recording.
        start(clip: id, until: to + 0.4)
    }

    /// Short pieces belong to the page they were started from.
    func stopClip() {
        if clipID != nil { pause() }
    }

    private func endClip() {
        clipID = nil
        clipEnd = nil
    }

    func toggle() { isPlaying ? pause() : play() }

    func toggle(_ url: URL) {
        if loadedURL == url { toggle() } else { load(url); play() }
    }

    func play() { start(clip: nil, until: nil) }

    private func start(clip: UUID?, until end: TimeInterval?) {
        guard let player, !isBlocked() else { return }
        clipID = clip
        clipEnd = end
        interrupted = false
        #if os(iOS)
        // Every time: a recording made in between has left the session set up for the microphone.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        holdsSession = true
        #endif
        guard player.play() else {
            endClip()
            isPlaying = false
            letGo()
            changed()
            return
        }
        isPlaying = true
        PixelStage.shared.show(.note)
        startTimer()
        changed()
    }

    func pause() {
        player?.pause()
        if let player { currentTime = player.currentTime }
        // A whole recording is likely to be resumed, a short piece is over.
        if clipID != nil { letGo() }
        endClip()
        interrupted = false
        isPlaying = false
        timer?.invalidate()
        changed()
    }

    func stop() {
        player?.stop()
        player = nil
        endClip()
        interrupted = false
        isPlaying = false
        timer?.invalidate()
        currentTime = 0
        loadedURL = nil
        letGo()
        changed()
    }

    /// Gives the sound back, so that what played in another app before can go on.
    private func letGo() {
        #if os(iOS)
        guard holdsSession else { return }
        // Later: the next recording may be started right after this one is stopped.
        Task { @MainActor in
            guard self.holdsSession, !self.isPlaying else { return }
            self.holdsSession = false
            // The microphone has the session now and gives it back itself.
            guard !self.isBlocked() else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }

    func seek(to t: TimeInterval, autoplay: Bool = false) {
        guard let player else { return }
        endClip()
        player.currentTime = max(0, min(t, duration))
        currentTime = player.currentTime
        if autoplay && !isPlaying { play() } else { changed() }
    }

    /// From this moment of this very recording, whatever was loaded before.
    func seek(in url: URL, to t: TimeInterval, autoplay: Bool = false) {
        load(url)
        guard loadedURL == url else { return }
        seek(to: t, autoplay: autoplay)
    }

    func skip(_ delta: TimeInterval) { seek(to: (player?.currentTime ?? currentTime) + delta) }

    private static let rates: [Float] = [1, 1.25, 1.5, 2, 0.75]

    static var savedRate: Float {
        let r = UserDefaults.standard.float(forKey: Prefs.playbackRate)
        return rates.contains(r) ? r : 1
    }

    func cycleRate() {
        let rates = Self.rates
        let idx = rates.firstIndex(of: rate) ?? 0
        rate = rates[(idx + 1) % rates.count]
    }

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
                if let end = self.clipEnd, player.currentTime >= end { self.pause() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor in
            // Another recording may have been started in the meantime.
            guard self.player.map(ObjectIdentifier.init) == finished else { return }
            self.isPlaying = false
            self.endClip()
            self.timer?.invalidate()
            self.currentTime = 0
            self.letGo()
            self.changed()
        }
    }

    // MARK: The system's player

    private func changed() {
        let started = isPlaying || currentTime > 0
        if started != isStarted { isStarted = started }
        updateNowPlaying()
        onChange?()
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let id = recordingID, clipID == nil, isPlaying || center.nowPlayingInfo != nil else {
            if center.nowPlayingInfo != nil { center.nowPlayingInfo = nil }
            #if os(macOS)
            center.playbackState = .stopped
            #endif
            return
        }
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: titleOf?(id) ?? loc("Запись"),
            MPMediaItemPropertyArtist: "Murmeow",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        #if os(macOS)
        center.playbackState = isPlaying ? .playing : .paused
        #endif
    }

    private func listenToRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.skipForwardCommand.preferredIntervals = [15]
        c.skipBackwardCommand.preferredIntervals = [15]
        c.changePlaybackRateCommand.supportedPlaybackRates = [0.75, 1, 1.25, 1.5, 2]
        on(c.playCommand) { p, _ in p.play(); return p.isPlaying }
        on(c.pauseCommand) { p, _ in p.pause(); return true }
        on(c.togglePlayPauseCommand) { p, _ in p.toggle(); return true }
        on(c.skipForwardCommand) { p, _ in p.skip(15); return true }
        on(c.skipBackwardCommand) { p, _ in p.skip(-15); return true }
        on(c.changePlaybackPositionCommand) { p, value in p.seek(to: value); return true }
        on(c.changePlaybackRateCommand) { p, value in p.rate = Float(value); return true }
    }

    private func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (AudioPlayer, Double) -> Bool) {
        command.addTarget { [weak self] event in
            let value = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime ?? Double((event as? MPChangePlaybackRateCommandEvent)?.playbackRate ?? 0)
            // The system calls on the main thread.
            return MainActor.assumeIsolated {
                guard let self, self.loadedURL != nil else { return .noActionableNowPlayingItem }
                return action(self, value) ? .success : .commandFailed
            }
        }
    }

    #if os(iOS)
    private func listenToSession() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                guard let self else { return }
                if type == .began, self.isPlaying {
                    let whole = self.clipID == nil
                    // Already taken away by the system.
                    self.holdsSession = false
                    self.pause()
                    self.interrupted = whole
                } else if type == .ended, self.interrupted {
                    self.interrupted = false
                    if options.contains(.shouldResume) { self.play() }
                }
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let reason = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            // Headphones pulled out: nobody wants the rest from the loudspeaker.
            guard reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { if self?.isPlaying == true { self?.pause() } }
        }
    }
    #endif
}
