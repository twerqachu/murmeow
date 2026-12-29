import Foundation

/// One small file with the user's data. A file that cannot be read is never overwritten: it is put aside first,
/// and the latest daily copy (see `Backups`) takes its place.
final class JSONFile<Value: Codable> {
    let url: URL
    private let backups: URL
    /// It is there but cannot be opened right now: writing would replace what we have not seen.
    private(set) var isLocked = false
    /// It was damaged, so what was loaded is a copy from an earlier day or nothing.
    private(set) var isOld = false

    /// For the sync, which must not take an old copy for the latest changes.
    var health: SyncShelf.Health { isLocked ? .locked : isOld ? .old : .good }

    init(_ name: String, in root: URL = FileStore.root) {
        url = root.appending(path: name)
        backups = root.appending(path: Backups.folder, directoryHint: .isDirectory)
    }

    func load() -> Value? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else {
            isLocked = true
            print("[Murmur] cannot open", url.lastPathComponent)
            return nil
        }
        if let v = try? JSONDecoder().decode(Value.self, from: data) { return v }
        print("[Murmur] damaged:", url.lastPathComponent)
        isOld = true
        let aside = url.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date.now.timeIntervalSince1970)).json")
        do { try FileManager.default.copyItem(at: url, to: aside) } catch { isLocked = true }
        for day in Backups.days(in: backups) {
            if let d = try? Data(contentsOf: day.appending(path: url.lastPathComponent)), let v = try? JSONDecoder().decode(Value.self, from: d) { return v }
        }
        return nil
    }

    @discardableResult
    func save(_ value: Value) -> Bool {
        guard !isLocked else { return false }
        do {
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
            return true
        } catch {
            print("[Murmur] not saved:", url.lastPathComponent, error)
            return false
        }
    }
}
