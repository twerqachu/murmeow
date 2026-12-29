import Foundation

/// On-disk layout (everything under Application Support, never leaves the device unless synced):
///
///     Recordings/<uuid>/audio.m4a
///     Recordings/<uuid>/picture.png
///     Unfinished/<uuid>.aac + .json, a recording under way
///     Not imported/…
///     Backups/<day>/…, Damaged/…, see `Backups`
///     Models/whisperkit/<model-id>/…
///     Models/gigaam/<model-id>/…
///     Models/diffusion/<model-id>/…
///     Models/gguf/<model-id>/<file>.gguf
///     Models/registry.json
enum FileStore {
    static let appGroupID = "group.app.murmeow.voice"

    /// Unit tests run inside the app: they must never see the real library.
    static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// A copy started with a home of its own for a look at the app. It still finds the user's settings and Keychain,
    /// so without this it would sync its made-up recordings into their real library. (On iOS the variable is always set.)
    static let isCopy: Bool = {
        #if os(macOS)
        ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil
        #else
        false
        #endif
    }()

    private static let testRoot = FileManager.default.temporaryDirectory.appending(path: "MurmurTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    static var root: URL {
        let url = isTesting ? testRoot : URL.applicationSupportDirectory.appending(path: "Murmur", directoryHint: .isDirectory)
        ensure(url)
        return url
    }

    /// Recordings under way, see `Draft`.
    static var draftsDir: URL { sub("Unfinished") }
    /// Shared files that could not be read, kept until the user decides.
    static var failedDir: URL { sub("Not imported") }

    /// Models can be downloaded again; in a copy in iCloud they would only take gigabytes.
    static func keepModelsOutOfBackup() {
        #if os(iOS)
        var url = modelsDir, v = URLResourceValues()
        v.isExcludedFromBackup = true
        do { try url.setResourceValues(v) } catch { print("[Murmur] models stay in the backup:", error) }
        #endif
    }

    static var recordingsDir: URL { sub("Recordings") }
    static var modelsDir: URL { sub("Models") }
    static var tempDir: URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "Murmur", directoryHint: .isDirectory)
        ensure(url)
        return url
    }

    /// Files dropped by the Share Extension, waiting for the app to import them.
    static var shareInbox: URL? {
        #if os(macOS)
        // The Share Extension is iOS-only. On macOS touching an unsigned group container
        // triggers a blocking "access data from other apps" privacy prompt.
        return nil
        #else
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else { return nil }
        let url = group.appending(path: "Inbox", directoryHint: .isDirectory)
        ensure(url)
        return url
        #endif
    }

    static func recordingDir(for id: UUID) -> URL {
        let url = recordingsDir.appending(path: id.uuidString, directoryHint: .isDirectory)
        ensure(url)
        return url
    }

    static func audioURL(for id: UUID) -> URL {
        recordingDir(for: id).appending(path: "audio.m4a")
    }

    static func pictureURL(for id: UUID) -> URL {
        recordingDir(for: id).appending(path: "picture.png")
    }

    static func deleteRecording(_ id: UUID) {
        try? FileManager.default.removeItem(at: recordingsDir.appending(path: id.uuidString))
    }

    static func sizeOfDirectory(_ url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in e {
            let v = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            total += Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
        }
        return total
    }

    private static func sub(_ name: String) -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        ensure(url)
        return url
    }

    private static func ensure(_ url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}

extension Int64 {
    var formattedBytes: String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        // "0 bytes" and not "Zero KB".
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: self)
    }
}
