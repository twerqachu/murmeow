import XCTest
@testable import Murmur

final class SpeechTests: XCTestCase {
    func testEveryLanguageHasAPack() {
        for l in SpeechLanguage.allCases where l != .auto { XCTAssertNotNil(ModelCatalog.tinyPack(for: l), l.rawValue) }
        XCTAssertEqual(ModelCatalog.tinyPack(for: .en)?.id, ModelCatalog.tinyID)
        XCTAssertEqual(ModelCatalog.tinyPack(for: .fr)?.id, "tinyasr-fr-de")
        XCTAssertEqual(ModelCatalog.tinyFiles(ModelCatalog.tinyPack(for: .ja)!), ["ja.tzf.gz"])
        XCTAssertEqual(ModelCatalog.tinyFiles(ModelCatalog.speech[0]).count, 3)
    }

    func testLanguageIsNotGuessedFromNoise() {
        // A noisy street in Russian: the guess is Kyrgyz.
        XCTAssertEqual(TinyASREngine.choose(any: ("ky", 0.93), ours: ("ru", 0.06), ready: ("ru", 0.9)), .ours(.ru))
        XCTAssertEqual(TinyASREngine.choose(any: ("tr", 0.5), ours: ("tr", 0.55), ready: ("ru", 0.4)), .ours(.ru))
        XCTAssertEqual(TinyASREngine.choose(any: ("tr", 0.97), ours: ("tr", 0.98), ready: ("ru", 0.01)), .ours(.tr))
        XCTAssertEqual(TinyASREngine.choose(any: ("pl", 0.99), ours: ("uk", 0.01), ready: ("uk", 0.01)), .foreign)
        XCTAssertEqual(TinyASREngine.choose(any: nil, ours: nil, ready: nil), .nobody)
    }

    func testPhrases() {
        let ru = TinyASREngine.phrases([.init(text: "Привет.", start: 0, end: 0.4), .init(text: "Я", start: 0.5, end: 0.6), .init(text: "дома", start: 0.7, end: 1), .init(text: "потом", start: 4, end: 4.5)])
        XCTAssertEqual(ru.map(\.text), ["Привет.", "Я дома", "потом"])
        XCTAssertEqual(ru[1].words?.count, 2)
        let zh = TinyASREngine.phrases([.init(text: "你", start: 0, end: 0.2), .init(text: "好。", start: 0.2, end: 0.4, join: true), .init(text: "再", start: 0.6, end: 0.8)])
        XCTAssertEqual(zh.map(\.text), ["你好。", "再"])
        XCTAssertNil(zh[0].words)
    }

    func testGunzip() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.bin"), packed = dir.appending(path: "a.bin.gz"), out = dir.appending(path: "b.bin")
        let data = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: ($0 &* 2_654_435_761) >> 13) })
        try data.write(to: file)
        #if os(macOS)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        p.arguments = ["-k", file.path]
        try p.run()
        p.waitUntilExit()
        #endif
        try Gunzip.unpack(packed, to: out)
        XCTAssertEqual(try Data(contentsOf: out), data)
        // Cut short: refused, and nothing is left under the final name.
        try FileManager.default.removeItem(at: out)
        try Data(contentsOf: packed).dropLast(1000).write(to: packed)
        XCTAssertThrowsError(try Gunzip.unpack(packed, to: out))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }
}
