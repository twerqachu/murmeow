import Foundation

/// Cloud sync is planned but not implemented yet. Every provider exposes the same
/// surface so the UI and the export format are ready.
///
/// Export layout per recording (already produced by `MarkdownExporter`):
///     <Title>/audio.m4a, transcript.json, transcript.md, summary.md, meta.json
protocol SyncProvider: Identifiable {
    var id: String { get }
    var name: String { get }
    var symbol: String { get }
    var detail: String { get }
    var isImplemented: Bool { get }
    func connect() async throws
    func upload(_ recordingID: UUID) async throws
}

enum SyncError: LocalizedError {
    case notImplemented(String)
    var errorDescription: String? {
        switch self {
        case .notImplemented(let name): loc("Синхронизация с \(name) появится в следующей версии.")
        }
    }
}

struct PlannedSyncProvider: SyncProvider {
    let id: String
    let name: String
    let symbol: String
    let detail: String
    let isImplemented = false

    // TODO: iCloud Drive — ubiquity container + NSFileCoordinator.
    // TODO: Google Drive — Google Sign-In + Drive REST v3 (multipart upload, appDataFolder or user folder).
    // TODO: Dropbox — SwiftyDropbox, /Apps/Murmur.
    // TODO: OneDrive — MSAL + Microsoft Graph.
    // TODO: Yandex Disk / Nextcloud — WebDAV.
    // TODO: "Sync to folder" — security-scoped bookmark to any File Provider location.
    func connect() async throws { throw SyncError.notImplemented(name) }
    func upload(_ recordingID: UUID) async throws { throw SyncError.notImplemented(name) }
}

enum SyncCatalog {
    static let providers: [PlannedSyncProvider] = [
        .init(id: "icloud", name: "iCloud Drive", symbol: "icloud.fill", detail: loc("Между iPhone, iPad и Mac")),
        .init(id: "gdrive", name: "Google Drive", symbol: "externaldrive.fill.badge.icloud", detail: loc("Папка Murmeow в вашем Drive")),
        .init(id: "dropbox", name: "Dropbox", symbol: "shippingbox.fill", detail: loc("Приложения / Murmeow")),
        .init(id: "onedrive", name: "OneDrive", symbol: "cloud.fill", detail: "Microsoft 365"),
        .init(id: "yandex", name: loc("Яндекс Диск"), symbol: "opticaldiscdrive.fill", detail: loc("Через WebDAV")),
        .init(id: "webdav", name: "WebDAV / Nextcloud", symbol: "server.rack", detail: loc("Свой сервер")),
        .init(id: "folder", name: loc("Любая папка"), symbol: "folder.fill.badge.gearshape", detail: loc("Через приложение «Файлы»")),
    ]
}
