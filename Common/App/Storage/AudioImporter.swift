import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Converts any audio (Telegram/WhatsApp .ogg/.opus voice notes, mp3, wav, m4a, video files…)
/// into the app's canonical AAC .m4a. Everything happens locally.
enum AudioImporter {
    static let types: [UTType] = [.audio, .movie, .mpeg4Audio]

    enum ImportError: LocalizedError {
        case unreadable(String)
        var errorDescription: String? {
            switch self {
            case .unreadable(let name): loc("Не удалось прочитать аудио: \(name)")
            }
        }
    }

    struct Result {
        var duration: Double
        var waveform: [Float]
    }

    /// Copies/converts `source` into `destination` (.m4a).
    static func importAudio(from source: URL, to destination: URL) async throws -> Result {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }

        // Work on a private copy: files from other apps may vanish or be locked.
        let local = FileStore.tempDir.appending(path: UUID().uuidString + "." + (source.pathExtension.isEmpty ? "dat" : source.pathExtension))
        try FileManager.default.copyItem(at: source, to: local)
        defer { try? FileManager.default.removeItem(at: local) }

        try? FileManager.default.removeItem(at: destination)

        if source.pathExtension.lowercased() == "m4a", let file = try? AVAudioFile(forReading: local),
           file.fileFormat.settings[AVFormatIDKey] as? UInt32 == kAudioFormatMPEG4AAC {
            try FileManager.default.copyItem(at: local, to: destination)
        } else if (try? AVAudioFile(forReading: local)) != nil {
            try transcodeWithAudioFile(local, to: destination)
        } else {
            try await exportWithAsset(local, to: destination)
        }

        let duration = (try? AVAudioFile(forReading: destination)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0
        let waveform = (try? WaveformExtractor.bars(from: destination, count: 96)) ?? []
        return Result(duration: duration, waveform: waveform)
    }

    /// AVAudioFile reads Ogg/Opus, FLAC, WAV, MP3, CAF… on iOS 26 / macOS 26.
    private static func transcodeWithAudioFile(_ src: URL, to dst: URL) throws {
        let input = try AVAudioFile(forReading: src)
        let format = input.processingFormat
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: min(format.sampleRate, 48_000),
            AVNumberOfChannelsKey: min(format.channelCount, 2),
        ]
        // Low sample rates (dictaphones, calls) don't allow this much; the encoder picks its own.
        if format.sampleRate >= 44_100 { settings[AVEncoderBitRateKey] = 96_000 }
        let output = try AVAudioFile(forWriting: dst, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        let frames: AVAudioFrameCount = 32_768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw ImportError.unreadable(src.lastPathComponent)
        }
        while input.framePosition < input.length {
            try input.read(into: buffer, frameCount: frames)
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
        }
    }

    /// Video containers and anything AVAudioFile can't open.
    private static func exportWithAsset(_ src: URL, to dst: URL) async throws {
        let asset = AVURLAsset(url: src)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw ImportError.unreadable(src.lastPathComponent)
        }
        do {
            try await session.export(to: dst, as: .m4a)
        } catch {
            throw ImportError.unreadable(src.lastPathComponent)
        }
    }

    /// Decodes any supported file to 16 kHz mono Float32 — the input format of speech models.
    static func loadMono16k(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target) else {
            throw ImportError.unreadable(url.lastPathComponent)
        }
        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(file.length) / file.processingFormat.sampleRate * 16_000) + 1024)
        let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384)!
        let outBuf = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 16_384)!
        var finished = false
        while true {
            outBuf.frameLength = 0
            var err: NSError?
            let status = converter.convert(to: outBuf, error: &err) { _, outStatus in
                if finished { outStatus.pointee = .endOfStream; return nil }
                do {
                    try file.read(into: inBuf, frameCount: 16_384)
                } catch { finished = true; outStatus.pointee = .endOfStream; return nil }
                if inBuf.frameLength == 0 { finished = true; outStatus.pointee = .endOfStream; return nil }
                outStatus.pointee = .haveData
                return inBuf
            }
            if let err { throw err }
            if outBuf.frameLength > 0, let ch = outBuf.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(outBuf.frameLength)))
            }
            if status == .endOfStream || status == .error { break }
        }
        return samples
    }
}

enum WaveformExtractor {
    /// RMS per bucket, normalized to 0…1 with a soft curve so quiet speech is still visible.
    static func bars(from url: URL, count: Int) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let total = file.length
        guard total > 0 else { return Array(repeating: 0.05, count: count) }
        let perBar = max(AVAudioFramePosition(1), total / AVAudioFramePosition(count))
        let chunk = AVAudioFrameCount(min(perBar, 65_536))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { return [] }
        var result: [Float] = []
        for i in 0..<count {
            file.framePosition = AVAudioFramePosition(i) * perBar
            try? file.read(into: buffer, frameCount: chunk)
            guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { result.append(0); continue }
            var sum: Float = 0
            let n = Int(buffer.frameLength)
            for j in stride(from: 0, to: n, by: 4) { sum += data[j] * data[j] }
            result.append(sqrt(sum / Float(max(1, n / 4))))
        }
        let peak = max(result.max() ?? 1, 0.0001)
        return result.map { max(0.04, pow($0 / peak, 0.6)) }
    }
}
