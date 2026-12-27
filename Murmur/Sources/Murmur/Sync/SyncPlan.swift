import CryptoKit
import Foundation

/// A recording as it lies in the folder or on the server: everything the library knows about it except sound and picture.
struct SyncRecord: Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var hasCustomTitle: Bool
    var createdAt: Date
    var duration: Double
    var source: String
    var originalFileName: String?
    var isFavorite: Bool
    var markers: [Double]
    var waveform: [Float]
    var requestedLanguage: String
    var transcript: Data?
    var history: Data?
    var analysis: Data?
    var states: Data?
    var replyTo: Data?
    var speaker: String?
    var promises: Data?
    var picture: Data?

    init(_ r: Recording) {
        id = r.id; title = r.title; hasCustomTitle = r.hasCustomTitle; createdAt = r.createdAt; duration = r.duration
        source = r.sourceRaw; originalFileName = r.originalFileName; isFavorite = r.isFavorite; markers = r.markers
        waveform = r.waveform; requestedLanguage = r.requestedLanguage; transcript = r.transcriptData
        history = r.transcriptHistoryData; analysis = r.analysisData; states = r.itemStateData; replyTo = r.replyToData
        speaker = r.speakerRaw; promises = r.promisesData; picture = r.pictureData
    }

    var hasAudio: Bool { source != Recording.Source.typed.rawValue }

    func write(to r: Recording) {
        r.title = title; r.hasCustomTitle = hasCustomTitle; r.createdAt = createdAt; r.duration = duration
        r.sourceRaw = source; r.originalFileName = originalFileName; r.isFavorite = isFavorite; r.markers = markers
        r.waveform = waveform; r.requestedLanguage = requestedLanguage; r.transcriptData = transcript
        r.transcriptHistoryData = history; r.analysisData = analysis; r.itemStateData = states; r.replyToData = replyTo
        r.speakerRaw = speaker; r.promisesData = promises; r.pictureData = picture
    }

    func make() -> Recording {
        let r = Recording(id: id, title: title, createdAt: createdAt, duration: duration, source: .init(rawValue: source) ?? .imported)
        write(to: r)
        return r
    }

    /// The same on every device for the same content.
    var fingerprint: String {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return SHA256.hash(data: (try? e.encode(self)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }
}

/// What to do with one recording, told from three sides: here, in the folder, and as both were when they last agreed.
enum SyncPlan {
    struct Side: Equatable { var print: String; var modified: Date }

    enum Action: Equatable {
        case nothing, upload, download
        /// Changed in both places: the later one stays, the other is kept next to it.
        case conflict(keepLocal: Bool)
        case deleteThere, deleteHere
        /// A deletion with nothing left to delete.
        case forget
    }

    /// `deletedHere` is only set when the user deleted it. A recording that is merely missing is never taken for a deleted one:
    /// a library that was lost, or a folder still being downloaded, must not empty the other side.
    static func decide(local: Side?, remote: Side?, base: String?, deletedHere: Bool, deletedThere: Date?) -> Action {
        // Put back after it was deleted.
        let gone = deletedThere.map { d in remote.map { $0.modified <= d } ?? true } ?? false
        if local == nil, deletedHere {
            if gone { return .forget }
            guard let remote else { return .forget }
            // Someone went on working on it: it comes back.
            return remote.print == base ? .deleteThere : .download
        }
        if gone {
            guard let local else { return .nothing }
            return local.print == base ? .deleteHere : .upload
        }
        switch (local, remote) {
        case (nil, nil): return .nothing
        case (_?, nil): return .upload
        case (nil, _?): return .download
        case (let l?, let r?):
            if l.print == r.print { return .nothing }
            if l.print == base { return .download }
            if r.print == base { return .upload }
            return .conflict(keepLocal: l.modified > r.modified)
        }
    }
}
