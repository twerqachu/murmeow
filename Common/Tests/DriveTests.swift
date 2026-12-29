import CryptoKit
import SwiftData
import XCTest
@testable import Murmur

/// As much of Google Drive as Murmeow uses, in memory.
final class FakeDrive: URLProtocol, @unchecked Sendable {
    struct File { var meta: [String: Any]; var data: Data; var trashed = false; var made: Int }
    struct Upload { var meta: [String: Any]; var size: Int; var data = Data() }
    nonisolated(unsafe) static var files: [String: File] = [:]
    nonisolated(unsafe) static var uploads: [String: Upload] = [:]
    nonisolated(unsafe) static var log: [String] = []
    /// Answers the next requests with these instead.
    nonisolated(unsafe) static var trouble: [(Int, String)] = []
    /// Accepts only so much of each part.
    nonisolated(unsafe) static var bite = Int.max
    nonisolated(unsafe) static var dropsAfter: Int?
    nonisolated(unsafe) private static var count = 0
    private static let lock = NSLock()

    static func reset() { (files, uploads, log, trouble, bite, dropsAfter, count) = ([:], [:], [], [], .max, nil, 0) }
    static var configuration: URLSessionConfiguration { let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [FakeDrive.self]; return c }
    static func kind(_ k: String, trashed: Bool = false) -> [File] { files.values.filter { $0.trashed == trashed && ($0.meta["appProperties"] as? [String: String])?["kind"] == k } }

    override class func canInit(with r: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func stopLoading() {}

    override func startLoading() {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var body = request.httpBody ?? Data()
        if let s = request.httpBodyStream {
            s.open()
            var b = [UInt8](repeating: 0, count: 1 << 16)
            while case let n = s.read(&b, maxLength: b.count), n > 0 { body.append(contentsOf: b[0..<n]) }
            s.close()
        }
        guard let (code, headers, d) = Self.answer(request, body) else { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: d)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func json(_ v: Any) -> Data { try! JSONSerialization.data(withJSONObject: v) }
    private static func object(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }

    private static func answer(_ r: URLRequest, _ body: Data) -> (Int, [String: String], Data)? {
        let u = r.url!, q = Dictionary((URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { a, _ in a }
        let method = r.httpMethod!, path = u.path.replacingOccurrences(of: "/drive/v3/", with: ""), id = u.lastPathComponent
        log.append("\(method) \(path)")
        guard r.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true else { return (401, [:], Data()) }
        if !trouble.isEmpty { let t = trouble.removeFirst(); return (t.0, [:], json(["error": ["errors": [["reason": t.1]]]])) }
        func add(_ meta: [String: Any], _ d: Data) -> (Int, [String: String], Data) {
            for (k, v) in meta["appProperties"] as? [String: String] ?? [:] { precondition((k + v).utf8.count <= 124, "too long for Drive: \(k)") }
            count += 1
            let f = "file-\(count)-aaaaaaaaaaaaaaaaaaaaaaa"
            files[f] = File(meta: meta, data: d, made: count)
            return (200, [:], json(show(f)))
        }
        func show(_ f: String) -> [String: Any] { ["id": f, "appProperties": files[f]!.meta["appProperties"] ?? [:], "createdTime": String(format: "2026-12-26T00:00:%05d", files[f]!.made)] }

        if u.path.hasPrefix("/upload/") {
            if let s = q["session"] {
                guard var up = uploads[s] else { return (404, [:], Data()) }
                if !body.isEmpty {
                    let from = Int(r.value(forHTTPHeaderField: "Content-Range")!.dropFirst(6).split(separator: "-")[0])!
                    precondition(from == up.data.count, "not where it stopped")
                    if let d = dropsAfter { if d == 0 { return nil }; dropsAfter = d - 1 }
                    up.data += body.prefix(bite)
                    uploads[s] = up
                }
                if up.data.count == up.size { uploads[s] = nil; return add(up.meta, up.data) }
                return (308, up.data.isEmpty ? [:] : ["Range": "bytes=0-\(up.data.count - 1)"], Data())
            }
            if q["uploadType"] == "resumable" {
                let s = UUID().uuidString
                uploads[s] = Upload(meta: object(body), size: Int(r.value(forHTTPHeaderField: "X-Upload-Content-Length")!)!)
                return (200, ["Location": "https://www.googleapis.com/upload/drive/v3/files?session=\(s)"], Data())
            }
            let edge = Data(("--" + r.value(forHTTPHeaderField: "Content-Type")!.components(separatedBy: "boundary=")[1]).utf8), gap = Data("\r\n\r\n".utf8)
            let a = body.range(of: gap)!.upperBound, b = body.range(of: edge, in: a..<body.endIndex)!.lowerBound
            let c = body.range(of: gap, in: b..<body.endIndex)!.upperBound, d = body.range(of: edge, options: .backwards)!.lowerBound
            return add(object(body[a..<(b - 2)]), Data(body[c..<(d - 2)]))
        }
        switch (method, path) {
        case ("GET", "about"): return (200, [:], json(["user": ["permissionId": "77", "emailAddress": "me@example.com"]]))
        case ("GET", "changes/startPageToken"): return (200, [:], json(["startPageToken": "\(count)"]))
        case ("GET", "changes"):
            return (200, [:], json(["changes": files.filter { $0.value.made > Int(q["pageToken"]!)! }.map { ["fileId": $0.key] }, "newStartPageToken": "\(count)"]))
        case ("GET", "files"):
            // In pages of three.
            let ids = files.filter { !$0.value.trashed }.keys.sorted(), from = Int(q["pageToken"] ?? "0")!
            var out: [String: Any] = ["files": ids.dropFirst(from).prefix(3).map(show)]
            if from + 3 < ids.count { out["nextPageToken"] = "\(from + 3)" }
            return (200, [:], json(out))
        case ("POST", "files"): return add(object(body), Data())
        default: break
        }
        guard let f = files[id] else { return (404, [:], Data()) }
        switch method {
        case "DELETE": files[id] = nil; return (204, [:], Data())
        case "PATCH":
            let o = object(body)
            if o["trashed"] as? Bool == true { files[id]!.trashed = true }
            if let p = o["appProperties"] as? [String: String] { files[id]!.meta["appProperties"] = (f.meta["appProperties"] as! [String: String]).merging(p) { _, b in b } }
            return (200, [:], json(show(id)))
        default:
            guard let range = r.value(forHTTPHeaderField: "Range") else { return (200, [:], f.data) }
            let p = range.dropFirst(6).split(separator: "-").map { Int($0)! }
            guard p[0] < f.data.count else { return (416, [:], Data()) }
            let to = min(p[1], f.data.count - 1)
            return (206, ["Content-Range": "bytes \(p[0])-\(to)/\(f.data.count)"], f.data[p[0]...to])
        }
    }
}

/// The same devices as in `SyncTests`, over a Drive.
@MainActor
final class DriveTests: XCTestCase {
    typealias Device = SyncTests.Device

    override func setUp() async throws { FakeDrive.reset() }

    private func place(_ root: URL) -> DrivePlace { DrivePlace(root: root, configuration: FakeDrive.configuration, pause: 0.001) { _ in "key" } }
    private func device() throws -> Device { try Device { [self] in place($0) } }
    private func file(_ d: Device, _ r: Recording, _ name: String) -> URL { d.root.appending(path: "Recordings/\(r.id.uuidString)/\(name)") }
    private var noise: Data { Data((0..<9_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) }) }

    func testADriveDoesWhatAFolderDoes() async throws {
        let a = try device(), b = try device()
        let x = try a.add("x"), y = try a.add("y"), big = noise
        x.picture = Picture(scene: "s", style: .ink, seed: .max, modelName: "m")
        try big.write(to: file(a, x, "audio.m4a")); try Data("picture".utf8).write(to: file(a, x, "picture.png"))
        await a.run(); await b.run()
        XCTAssertNil(a.sync.error); XCTAssertNil(b.sync.error)
        XCTAssertEqual(b.titles, ["x", "y"])
        XCTAssertEqual(try Data(contentsOf: file(b, x, "audio.m4a")), big)
        XCTAssertEqual(try Data(contentsOf: file(b, x, "picture.png")), Data("picture".utf8))
        let twin = try XCTUnwrap(b.get(x.id))
        XCTAssertEqual(SyncRecord(twin).fingerprint, SyncRecord(x).fingerprint)
        XCTAssertEqual(FakeDrive.kind("folder").count, 1)
        // Nothing left to say, and nothing read but the list.
        FakeDrive.log = []
        await a.run(); await b.run()
        XCTAssertEqual(Set(FakeDrive.log), ["GET about", "GET files"])
        twin.title = "renamed"
        await b.run(); await a.run()
        XCTAssertEqual(x.title, "renamed")
        XCTAssertEqual(FakeDrive.kind("record").count, 2, "the replaced one is gone")
        // Both change it, one after the other.
        x.title = "from a"
        await a.run()
        try await Task.sleep(for: .milliseconds(20))
        twin.title = "from b, later"
        await b.run(); await a.run()
        XCTAssertEqual([x.title, twin.title], ["from b, later", "from b, later"])
        XCTAssertEqual(FakeDrive.kind("conflict").count, 1)
        try a.delete(y)
        await a.run(); await b.run()
        XCTAssertEqual(b.titles, ["from b, later"])
        XCTAssertEqual(FakeDrive.kind("audio", trashed: true).count, 1, "can be taken back")
        // Lost on one side, then on the other: nothing is emptied.
        try a.context.delete(model: Recording.self); try a.context.save()
        await a.run()
        XCTAssertEqual(a.titles, ["from b, later"])
        FakeDrive.reset()
        await b.run()
        XCTAssertEqual(b.titles, ["from b, later"])
        XCTAssertEqual(FakeDrive.kind("record").count, 1)
    }

    func testTwoWhoWriteAtOnceLoseNothing() async throws {
        let a = try device(), b = try device()
        let r = try a.add("one")
        let n = Notebook(name: "Trip", created: Date(timeIntervalSince1970: 1000), entries: []), k = n.id.uuidString
        a.books[k] = n
        await a.run(); await b.run()
        // Both have looked before either writes.
        let one = place(try folder()), two = place(try folder())
        for p in [one, two] { _ = try await p.open(); _ = try await p.look(); _ = try await p.keys("Notebooks") }
        func said(_ t: String, _ at: Double) -> SyncEnvelope { var e = SyncRecord(r); e.title = t; return SyncEnvelope(modified: .now.addingTimeInterval(at), record: e) }
        try await two.put(said("later", 20), note: Data(), sound: nil, picture: URL(filePath: "/none"))
        try await one.put(said("earlier", 10), note: Data(), sound: nil, picture: URL(filePath: "/none"))
        func book(_ id: UUID) throws -> SyncShelf.Paper { var m = n; m.entries = [.init(recording: id, added: Date(timeIntervalSince1970: 5))]; return .init(modified: .now, value: try JSONEncoder().encode(m)) }
        let p = UUID(), q = UUID()
        try await one.write(book(p), "Notebooks", k)
        try await two.write(book(q), "Notebooks", k)
        XCTAssertEqual(FakeDrive.kind("record").count, 2); XCTAssertEqual(FakeDrive.kind("paper").count, 2)
        await a.run(); await b.run()
        for d in [a, b] {
            XCTAssertNil(d.sync.error)
            XCTAssertEqual(d.titles, ["later"])
            XCTAssertEqual(Set(d.books[k]!.entries.map(\.recording)), [p, q])
        }
        XCTAssertEqual(FakeDrive.kind("record").count, 1); XCTAssertEqual(FakeDrive.kind("conflict").count, 1); XCTAssertEqual(FakeDrive.kind("paper").count, 1)
    }

    func testAnUploadGoesOnWhereItStopped() async throws {
        let a = try device(), b = try device(), r = try a.add("long"), big = noise
        try big.write(to: file(a, r, "audio.m4a"))
        // One part arrives, the second only in half, then the connection is gone.
        FakeDrive.bite = 3 << 20; FakeDrive.dropsAfter = 1
        await a.run()
        XCTAssertNotNil(a.sync.error)
        XCTAssertEqual(FakeDrive.kind("record").count, 0, "no record before its sound")
        XCTAssertEqual(FakeDrive.uploads.values.map(\.data.count), [3 << 20])
        FakeDrive.dropsAfter = nil
        await a.run(); await b.run()
        XCTAssertNil(a.sync.error)
        XCTAssertEqual(FakeDrive.kind("audio").count, 1)
        XCTAssertEqual(try Data(contentsOf: file(b, r, "audio.m4a")), big)
    }

    func testBusyIsWaitedOutAndFullIsSaid() async throws {
        let a = try device()
        try a.add("one")
        FakeDrive.trouble = [(429, ""), (403, "userRateLimitExceeded"), (503, ""), (401, "authError")]
        await a.run()
        XCTAssertNil(a.sync.error)
        XCTAssertEqual(FakeDrive.kind("record").count, 1)
        FakeDrive.trouble = [(403, "storageQuotaExceeded")]
        await a.run()
        XCTAssertEqual(a.sync.error, GoogleAccount.Failure.full.errorDescription)
        XCTAssertEqual(a.titles, ["one"])
    }

    func testChangesAreNoticed() async throws {
        let a = try device(), root = try folder()
        let mark = try await place(root).changes(since: nil).mark
        let quiet = try await place(root).changes(since: mark)
        XCTAssertFalse(quiet.changed)
        try a.add("one")
        await a.run()
        let news = try await place(root).changes(since: mark)
        XCTAssertTrue(news.changed)
    }

    func testSigningIn() throws {
        let a = GoogleAccount.Attempt(client: "123-abc.apps.googleusercontent.com")
        XCTAssertEqual(a.scheme, "com.googleusercontent.apps.123-abc")
        let q = Dictionary(uniqueKeysWithValues: URLComponents(url: a.url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        XCTAssertEqual(q["redirect_uri"], "com.googleusercontent.apps.123-abc:/oauth2redirect")
        XCTAssertEqual(q["scope"], GoogleAccount.scope)
        XCTAssertEqual(q["code_challenge"], Data(SHA256.hash(data: Data(a.verifier.utf8))).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: ""))
        XCTAssertGreaterThanOrEqual(a.verifier.count, 43)
        func back(_ s: String) -> URL { URL(string: a.scheme + ":/oauth2redirect?" + s)! }
        XCTAssertEqual(try a.code(back("state=\(a.state)&code=4/x")), "4/x")
        XCTAssertThrowsError(try a.code(back("state=other&code=4/x")))
        XCTAssertThrowsError(try a.code(back("state=\(a.state)&error=access_denied"))) { XCTAssertEqual($0 as? GoogleAccount.Failure, .access) }
    }
}
