import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class AudioRecorder: NSObject {
    enum State: Equatable { case idle, recording, paused }

    private(set) var state: State = .idle {
        didSet { if state != oldValue { onState?(state, elapsed) } }
    }
    @ObservationIgnored var onState: ((State, TimeInterval) -> Void)?
    private(set) var elapsed: TimeInterval = 0
    /// Last meter readings (0…1), newest last — drives the live waveform. Enough for one per column on the widest screen.
    private(set) var levels: [Float] = Array(repeating: 0, count: 400)
    /// Smoothed current level for glow/aurora effects.
    private(set) var level: Float = 0
    private(set) var markers: [TimeInterval] = []
    var permissionDenied = false

    private var recorder: AVAudioRecorder?
    private var meterTimer: Timer?
    private(set) var fileURL: URL?
    private var allSamples: [Float] = []
    private var draft: Draft?
    private var draftSaved = Date.distantPast
    /// Paused by a call or another app, not by the user.
    private(set) var interrupted = false
    /// The system closed the file: what is in it is safe, but nothing can be added.
    private(set) var isClosed = false

    override init() {
        super.init()
        #if os(iOS)
        listenToSession()
        #endif
    }

    func requestPermission() async -> Bool {
        let granted = await AVAudioApplication.requestRecordPermission()
        permissionDenied = !granted
        return granted
    }

    func start(_ about: Draft) async throws {
        guard await requestPermission() else { return }
        try activate()
        // Not .m4a: that one cannot be opened at all until it has been closed, so a crash would take everything.
        let url = Draft.audio(about.id)
        try about.save()
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 96_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let rec = try AVAudioRecorder(url: url, settings: settings)
        rec.delegate = self
        rec.isMeteringEnabled = true
        rec.prepareToRecord()
        guard rec.record() else { throw NSError(domain: "Murmeow", code: 1, userInfo: [NSLocalizedDescriptionKey: loc("Не удалось начать запись")]) }
        recorder = rec
        fileURL = url
        draft = about
        draftSaved = .now
        interrupted = false
        isClosed = false
        markers = []
        allSamples = []
        levels = Array(repeating: 0, count: levels.count)
        state = .recording
        startMetering()
    }

    func pause() {
        recorder?.pause()
        state = .paused
    }

    func resume() {
        interrupted = false
        guard !isClosed, let recorder, (try? activate()) != nil, recorder.record() else { state = .paused; return }
        state = .recording
    }

    private func activate() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        #endif
    }

    func addMarker() {
        markers.append(elapsed)
        saveDraft()
    }

    /// Everything about the recording except the sound, in case the app does not live to its end.
    private func saveDraft() {
        guard var d = draft else { return }
        d.markers = markers
        d.duration = elapsed
        d.waveform = Self.downsample(allSamples, to: 96)
        draft = d
        draftSaved = .now
        try? d.save()
    }

    #if os(iOS)
    private func listenToSession() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                guard let self else { return }
                if type == .began, self.state == .recording {
                    self.pause()
                    self.interrupted = true
                    self.saveDraft()
                } else if type == .ended, self.interrupted, options.contains(.shouldResume) {
                    self.resume()
                }
            }
        }
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closedBySystem() }
        }
    }
    #endif

    private func closedBySystem() {
        guard state != .idle else { return }
        isClosed = true
        state = .paused
        saveDraft()
    }

    /// Stops and returns the file + a compact waveform for the library card.
    func stop() -> Draft? {
        guard let recorder, var done = draft else { return nil }
        let duration = isClosed ? 0 : recorder.currentTime
        recorder.delegate = nil
        recorder.stop()
        meterTimer?.invalidate()
        meterTimer = nil
        self.recorder = nil
        state = .idle
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        done.duration = max(duration, elapsed)
        done.markers = markers
        done.waveform = Self.downsample(allSamples, to: 96)
        done.ended = .now
        try? done.save()
        elapsed = 0
        fileURL = nil
        draft = nil
        return done
    }

    func cancel() {
        recorder?.delegate = nil
        recorder?.stop()
        recorder?.deleteRecording()
        draft?.delete()
        draft = nil
        fileURL = nil
        recorder = nil
        meterTimer?.invalidate()
        meterTimer = nil
        state = .idle
        elapsed = 0
        level = 0
    }

    private func startMetering() {
        meterTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    private func tick() {
        guard let recorder, state == .recording else {
            level *= 0.85
            return
        }
        recorder.updateMeters()
        elapsed = recorder.currentTime
        let db = recorder.averagePower(forChannel: 0)
        // -55 dB → 0, 0 dB → 1, with a gentle curve.
        let linear = max(0, min(1, (db + 55) / 55))
        let shaped = pow(linear, 1.6)
        level = level * 0.6 + shaped * 0.4
        levels.removeFirst()
        levels.append(shaped)
        allSamples.append(shaped)
        if Date.now.timeIntervalSince(draftSaved) > 10 { saveDraft() }
    }

    static func downsample(_ values: [Float], to count: Int) -> [Float] {
        guard !values.isEmpty else { return Array(repeating: 0.05, count: count) }
        let bucket = max(1, values.count / count)
        var out: [Float] = []
        var i = 0
        while i < values.count && out.count < count {
            let slice = values[i..<min(values.count, i + bucket)]
            out.append(slice.max() ?? 0)
            i += bucket
        }
        let peak = max(out.max() ?? 1, 0.001)
        return out.map { max(0.04, $0 / peak) }
    }
}

extension AudioRecorder: AVAudioRecorderDelegate {
    /// Only comes here when nobody asked it to stop.
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in self.closedBySystem() }
    }
}
