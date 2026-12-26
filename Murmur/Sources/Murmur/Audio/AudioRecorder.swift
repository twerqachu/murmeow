import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class AudioRecorder: NSObject {
    enum State: Equatable { case idle, recording, paused }

    private(set) var state: State = .idle
    private(set) var elapsed: TimeInterval = 0
    /// Last ~120 meter readings (0…1), newest last — drives the live waveform.
    private(set) var levels: [Float] = Array(repeating: 0, count: 120)
    /// Smoothed current level for glow/aurora effects.
    private(set) var level: Float = 0
    private(set) var markers: [TimeInterval] = []
    var permissionDenied = false

    private var recorder: AVAudioRecorder?
    private var meterTimer: Timer?
    private(set) var fileURL: URL?
    private var allSamples: [Float] = []

    func requestPermission() async -> Bool {
        let granted = await AVAudioApplication.requestRecordPermission()
        permissionDenied = !granted
        return granted
    }

    func start() async throws {
        guard await requestPermission() else { return }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        #endif
        let url = FileStore.tempDir.appending(path: "rec-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 96_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let rec = try AVAudioRecorder(url: url, settings: settings)
        rec.isMeteringEnabled = true
        rec.prepareToRecord()
        guard rec.record() else { throw NSError(domain: "Murmeow", code: 1, userInfo: [NSLocalizedDescriptionKey: loc("Не удалось начать запись")]) }
        recorder = rec
        fileURL = url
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
        recorder?.record()
        state = .recording
    }

    func addMarker() {
        markers.append(elapsed)
    }

    /// Stops and returns the file + a compact waveform for the library card.
    func stop() -> (url: URL, duration: TimeInterval, markers: [TimeInterval], waveform: [Float])? {
        guard let recorder, let fileURL else { return nil }
        let duration = recorder.currentTime
        recorder.stop()
        meterTimer?.invalidate()
        meterTimer = nil
        self.recorder = nil
        state = .idle
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        let finalDuration = max(duration, elapsed)
        elapsed = 0
        return (fileURL, finalDuration, markers, Self.downsample(allSamples, to: 96))
    }

    func cancel() {
        recorder?.stop()
        recorder?.deleteRecording()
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
