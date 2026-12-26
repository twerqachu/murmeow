import CryptoKit
import Foundation

/// Downloads one file in parallel byte ranges and survives broken connections.
///
/// Next to the destination live `<file>.part` (the bytes, written in place) and
/// `<file>.part.json` (how much of every chunk has arrived). After a dropped connection,
/// a pause or an app restart only the missing bytes are requested.
///
/// Each worker owns a `URLSession`: ranges sent through one session would share a single
/// HTTP/2 connection, and one drop would take all of them down.
final class ChunkedDownloader: @unchecked Sendable {
    struct Config {
        var connections = 4
        var chunkSize: Int64 = 8 << 20
        /// A connection that delivers nothing for this long is considered dead.
        var stallTimeout: TimeInterval = 20
        /// Attempts in a row without a single new byte before giving up (about 10 minutes).
        var maxFailures = 40
        var maxDelay: TimeInterval = 15
    }

    struct Item {
        var request: URLRequest
        var destination: URL
        /// Exact size and content hash when the hub reported them.
        var size: Int64?
        var sha256: String?
    }

    enum Phase: Hashable { case downloading, waiting, verifying
        /// Waits for a network that is not paid by the megabyte.
        case held
    }

    enum Failure: LocalizedError {
        case http(Int, retryAfter: TimeInterval?), incomplete, noRanges, changed, corrupted, noSpace(Int64)

        var errorDescription: String? {
            switch self {
            case .http(401, _), .http(403, _): loc("Нет доступа. Добавьте токен Hugging Face в настройках")
            case .http(404, _): loc("Файл не найден на сервере")
            case .http(let code, _): loc("Сервер ответил ошибкой \(code)")
            case .incomplete: loc("Соединение оборвалось. Скачанное сохранено")
            case .noRanges: loc("Сервер не поддерживает докачку")
            case .changed: loc("Файл на сервере изменился. Скачайте модель заново")
            case .corrupted: loc("Файл скачался с ошибкой. Скачайте модель заново")
            case .noSpace(let bytes): loc("Не хватает места: нужно ещё \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
            }
        }
    }

    typealias Progress = @Sendable (_ received: Int64, _ phase: Phase) -> Void

    private let config: Config
    private let streams: [RangeStream]

    init(config: Config = Config()) {
        self.config = config
        streams = (0..<config.connections).map { _ in RangeStream(stallTimeout: config.stallTimeout) }
    }

    /// Must be called when done: a URLSession keeps its delegate alive until invalidated.
    func invalidate() { streams.forEach { $0.invalidate() } }

    /// Size of a file the hub didn't describe; nil when the server doesn't tell.
    func size(of request: URLRequest, onWait: () -> Void) async throws -> Int64? {
        let total = try await retrying(onWait: onWait) { try await self.streams[0].probe(request).total }
        return total >= 0 ? total : nil
    }

    // MARK: File

    func download(_ item: Item, progress: @escaping Progress) async throws {
        do {
            try await attempt(item, progress: progress)
        } catch let e as Failure {
            // The partial data is unusable; start this file over once.
            switch e {
            case .changed, .corrupted: try await attempt(item, progress: progress)
            default: throw e
            }
        }
    }

    private func attempt(_ item: Item, progress: @escaping Progress) async throws {
        try FileManager.default.createDirectory(at: item.destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        var total = item.size ?? -1
        var identity = item.sha256 ?? ""
        var etag: String?
        var ranged = true
        if item.size == nil {
            let probe = try await retrying(onWait: { progress(0, .waiting) }) { try await self.streams[0].probe(item.request) }
            (total, etag, ranged) = (probe.total, probe.etag, probe.ranged)
            identity = etag ?? ""
        }

        let part = try PartFile(destination: item.destination, total: total, identity: identity,
                                chunkSize: ranged ? config.chunkSize : max(total, 1), resumable: ranged)
        defer { part.close() }
        try Self.checkSpace(for: max(0, total - part.received), at: item.destination)
        progress(part.received, .downloading)

        let expectedTag = etag
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for stream in ranged ? streams : [streams[0]] {
                    group.addTask {
                        while let chunk = part.claim() {
                            try await self.fetch(chunk, of: part, via: stream, request: item.request, etag: expectedTag, progress: progress)
                        }
                    }
                }
                try await group.waitForAll()
            }
        } catch {
            if case Failure.changed = error { part.discard() }
            throw error
        }

        progress(part.received, .verifying)
        part.close()
        if let sha = item.sha256, try await Self.sha256(of: part.url) != sha.lowercased() {
            part.discard()
            throw Failure.corrupted
        }
        try part.commit()
        progress(part.received, .downloading)
    }

    private func fetch(_ chunk: Int, of part: PartFile, via stream: RangeStream, request: URLRequest, etag: String?,
                       progress: @escaping Progress) async throws {
        try await retrying(madeProgress: { part.takeProgressFlag(chunk) }, onWait: { progress(part.received, .waiting) }) {
            guard let range = part.missingRange(chunk) else { return }
            var r = request
            if part.resumable { r.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range") }
            try await stream.run(r) { http in
                if http.statusCode == 206 {
                    guard let served = ContentRange(http), served.start == range.lowerBound else { throw Failure.noRanges }
                    guard served.total == part.total else { throw Failure.changed }
                    if let etag, let now = http.value(forHTTPHeaderField: "ETag"), now != etag { throw Failure.changed }
                } else if part.resumable, range.lowerBound > 0 || range.upperBound < part.total {
                    // 200 carries the whole file, which is only usable when we asked for all of it.
                    throw Failure.noRanges
                }
            } onData: { data in
                if let received = try part.write(data, chunk: chunk) { progress(received, .downloading) }
            }
            guard part.isComplete(chunk, streamEnded: true) else { throw Failure.incomplete }
        }
    }

    // MARK: Retry

    /// Repeats `work` through network trouble. Gives up on errors a retry can't fix.
    func retrying<T>(madeProgress: () -> Bool = { false }, onWait: () -> Void = {}, _ work: () async throws -> T) async throws -> T {
        var failures = 0
        while true {
            do {
                try Task.checkCancellation()
                return try await work()
            } catch {
                try Task.checkCancellation()
                guard Self.isTransient(error) else { throw error }
                failures = madeProgress() ? 1 : failures + 1
                guard failures < config.maxFailures else { throw error }
                onWait()
                var delay = min(config.maxDelay, 0.5 * pow(2, Double(min(failures, 10) - 1)))
                if case Failure.http(_, let after?) = error { delay = max(delay, min(after, 120)) }
                try await Task.sleep(for: .seconds(delay * .random(in: 0.8...1.2)))
            }
        }
    }

    static func isTransient(_ error: Error) -> Bool {
        switch error {
        case Failure.http(let code, _): return code == 408 || code == 429 || code >= 500
        case Failure.incomplete: return true
        case let e as URLError:
            switch e.code {
            case .badURL, .unsupportedURL, .userAuthenticationRequired, .appTransportSecurityRequiresSecureConnection,
                 .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return false
            default: return true
            }
        default: return false
        }
    }

    // MARK: Helpers

    private static func checkSpace(for bytes: Int64, at url: URL) throws {
        let dir = url.deletingLastPathComponent()
        guard let free = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
              free > 0 else { return }
        if free < bytes { throw Failure.noSpace(bytes - free) }
    }

    private static func sha256(of url: URL) async throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            let more = try autoreleasepool {
                guard let data = try file.read(upToCount: 4 << 20), !data.isEmpty else { return false }
                hash.update(data: data)
                return true
            }
            if !more { break }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// `Content-Range: bytes 0-9/100`
private struct ContentRange {
    var start: Int64
    var total: Int64

    init?(_ http: HTTPURLResponse) {
        guard let value = http.value(forHTTPHeaderField: "Content-Range") else { return nil }
        let numbers = value.split(whereSeparator: { !$0.isNumber }).compactMap { Int64($0) }
        guard numbers.count == 3 else { return nil }
        (start, total) = (numbers[0], numbers[2])
    }
}

// MARK: - Partial file

/// The `.part` file plus the record of which bytes are already in it.
private final class PartFile: @unchecked Sendable {
    private struct Record: Codable {
        var total: Int64
        var identity: String
        var chunkSize: Int64
        var done: [Int64]
    }

    let url: URL
    let resumable: Bool
    var total: Int64 { record.total }

    private let destination: URL
    private let recordURL: URL
    private let file: FileHandle
    private let lock = NSLock()
    private var record: Record
    private var claimed: Set<Int> = []
    private var progressed: Set<Int> = []
    private var isOpen = true
    private var lastSave = Date.distantPast
    private var lastReport = Date.distantPast

    init(destination: URL, total: Int64, identity: String, chunkSize: Int64, resumable: Bool) throws {
        self.destination = destination
        self.resumable = resumable
        url = destination.appendingPathExtension("part")
        recordURL = destination.appendingPathExtension("part.json")

        let count = total > 0 ? Int((total + chunkSize - 1) / chunkSize) : (total == 0 ? 0 : 1)
        record = Record(total: total, identity: identity, chunkSize: chunkSize, done: Array(repeating: 0, count: count))
        let fm = FileManager.default
        if resumable, fm.fileExists(atPath: url.path), let data = try? Data(contentsOf: recordURL),
           let saved = try? JSONDecoder().decode(Record.self, from: data),
           saved.total == total, saved.identity == identity, saved.chunkSize == chunkSize, saved.done.count == count {
            record = saved
        } else {
            try? fm.removeItem(at: recordURL)
            guard fm.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        }
        file = try FileHandle(forUpdating: url)
        if total > 0 { try file.truncate(atOffset: UInt64(total)) }
    }

    var received: Int64 { lock.withLock { record.done.reduce(0, +) } }

    /// Hands out the next chunk nobody is working on.
    func claim() -> Int? {
        lock.withLock {
            guard let i = record.done.indices.first(where: { !claimed.contains($0) && !(record.total >= 0 && record.done[$0] >= length($0)) })
            else { return nil }
            claimed.insert(i)
            return i
        }
    }

    func missingRange(_ i: Int) -> Range<Int64>? {
        lock.withLock {
            if !resumable { record.done[i] = 0 }
            guard record.total >= 0 else { return 0..<Int64.max }
            let start = Int64(i) * record.chunkSize
            let from = start + record.done[i], to = start + length(i)
            return from < to ? from..<to : nil
        }
    }

    func isComplete(_ i: Int, streamEnded: Bool) -> Bool {
        lock.withLock { record.total >= 0 ? record.done[i] >= length(i) : streamEnded }
    }

    /// True once per retry if new bytes arrived since the last call.
    func takeProgressFlag(_ i: Int) -> Bool { lock.withLock { progressed.remove(i) != nil } }

    /// Returns the total received when it is time to refresh the UI.
    func write(_ data: Data, chunk i: Int) throws -> Int64? {
        try lock.withLock {
            guard isOpen else { throw CancellationError() }
            let room = record.total >= 0 ? length(i) - record.done[i] : Int64.max
            let bytes = data.prefix(Int(min(Int64(data.count), room)))
            guard !bytes.isEmpty else { return nil }
            try file.seek(toOffset: UInt64(Int64(i) * record.chunkSize + record.done[i]))
            try file.write(contentsOf: bytes)
            record.done[i] += Int64(bytes.count)
            progressed.insert(i)
            let now = Date()
            if now.timeIntervalSince(lastSave) > 1 { save(); lastSave = now }
            guard now.timeIntervalSince(lastReport) > 0.2 else { return nil }
            lastReport = now
            return record.done.reduce(0, +)
        }
    }

    func close() {
        lock.withLock {
            guard isOpen else { return }
            isOpen = false
            save()
            try? file.close()
        }
    }

    func discard() {
        close()
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: recordURL)
    }

    func commit() throws {
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: url, to: destination)
        try? FileManager.default.removeItem(at: recordURL)
    }

    private func length(_ i: Int) -> Int64 { min(record.chunkSize, record.total - Int64(i) * record.chunkSize) }

    private func save() {
        guard resumable, let data = try? JSONEncoder().encode(record) else { return }
        try? data.write(to: recordURL, options: .atomic)
    }
}

// MARK: - One connection

/// Streams one response at a time over its own connection.
private final class RangeStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Job {
        var onResponse: (HTTPURLResponse) throws -> Void
        var onData: (Data) throws -> Void
        var continuation: CheckedContinuation<Void, Error>
        var failure: Error?
    }

    private var session: URLSession!
    private var jobs: [Int: Job] = [:]
    private let lock = NSLock()

    init(stallTimeout: TimeInterval) {
        super.init()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = stallTimeout
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.allowsExpensiveNetworkAccess = UserDefaults.standard.bool(forKey: Prefs.cellularDownloads)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: c, delegate: self, delegateQueue: queue)
    }

    func invalidate() { session.invalidateAndCancel() }

    /// Asks for the first byte to learn the size, the version and whether ranges work.
    func probe(_ request: URLRequest) async throws -> (total: Int64, etag: String?, ranged: Bool) {
        struct Enough: Error {}
        var r = request
        r.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        var result: (Int64, String?, Bool) = (-1, nil, false)
        do {
            try await run(r) { http in
                let tag = http.value(forHTTPHeaderField: "ETag").flatMap { $0.hasPrefix("W/") ? nil : $0 }
                if http.statusCode == 206, let range = ContentRange(http) {
                    result = (range.total, tag, true)
                } else {
                    result = (http.statusCode == 206 ? -1 : http.expectedContentLength, tag, false)
                }
                throw Enough()
            } onData: { _ in }
        } catch is Enough {}
        return result
    }

    func run(_ request: URLRequest, onResponse: @escaping (HTTPURLResponse) throws -> Void, onData: @escaping (Data) throws -> Void) async throws {
        var r = request
        // Byte ranges only make sense for the stored bytes, not a compressed copy.
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: r)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { jobs[task.taskIdentifier] = Job(onResponse: onResponse, onData: onData, continuation: continuation) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func fail(_ task: URLSessionTask, _ error: Error) {
        lock.withLock { if jobs[task.taskIdentifier]?.failure == nil { jobs[task.taskIdentifier]?.failure = error } }
        task.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var next = request
        let original = task.originalRequest
        for header in ["Range", "Accept-Encoding"] {
            next.setValue(original?.value(forHTTPHeaderField: header), forHTTPHeaderField: header)
        }
        // The hub token must not reach the storage host the hub redirects to.
        let sameHost = next.url?.host() == original?.url?.host()
        next.setValue(sameHost ? original?.value(forHTTPHeaderField: "Authorization") : nil, forHTTPHeaderField: "Authorization")
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let job = lock.withLock { jobs[dataTask.taskIdentifier] }
        do {
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard (200..<300).contains(http.statusCode) else {
                throw ChunkedDownloader.Failure.http(http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
            }
            try job?.onResponse(http)
            completionHandler(.allow)
        } catch {
            fail(dataTask, error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let job = lock.withLock { jobs[dataTask.taskIdentifier] }
        guard let job, job.failure == nil else { return }
        do { try job.onData(data) } catch { fail(dataTask, error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let job = lock.withLock({ jobs.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let e = job.failure ?? error { job.continuation.resume(throwing: e) } else { job.continuation.resume() }
    }
}
