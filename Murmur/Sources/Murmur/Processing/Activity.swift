import Foundation

/// The one thing the home screen shows as happening right now.
struct Activity: Equatable {
    var kind: WorkKind
    /// What it syncs with.
    var place: SyncMark?
    var progress: Double?
    var title: String
    /// Which recording or model it is about.
    var subject = ""
    var recordingID: UUID?
    /// Other jobs waiting or running besides this one.
    var more = 0
}

extension AppModel {
    /// Work on a recording comes first, then file import, then model downloads.
    func activity(title name: (UUID) -> String?) -> Activity? {
        #if DEBUG
        // Testing hook: `-MurmurWork entities` shows one stage.
        if let raw = UserDefaults.standard.string(forKey: "MurmurWork"), let k = WorkKind(rawValue: raw) {
            return Activity(kind: k, place: UserDefaults.standard.string(forKey: "MurmurPlace").flatMap(SyncMark.init), progress: k == .sync ? nil : 0.43, title: raw)
        }
        #endif
        let stages = processing.stages
        let downloads = models.downloads.sorted { $0.key < $1.key }
        if let (id, stage) = stages.first(where: { $0.value != .queued }) {
            var a = Activity(kind: .load, title: "", subject: name(id) ?? "", recordingID: id, more: stages.count - 1)
            switch stage {
            case .queued: break
            case .downloading(let p, let model):
                let held = models.downloads.values.contains { $0.phase == .held }, offline = held || models.downloads.values.contains { $0.phase == .waiting }
                a.kind = offline ? .offline : .download
                a.progress = p
                a.title = held ? loc("Жду Wi‑Fi") : offline ? loc("Жду интернет") : loc("Скачиваю модель · \(Int(p * 100))%")
                a.subject = model
            case .transcribing(let p):
                a.kind = p < 0.05 ? .load : .listen
                a.progress = p
                a.title = p < 0.05 ? loc("Готовлю распознавание") : loc("Перевожу голос в текст · \(Int(p * 100))%")
            case .analyzing(_, let step, let label):
                a.kind = step
                a.title = label
            }
            return a
        }
        if importing > 0 { return Activity(kind: .importing, title: loc("Импортирую аудио"), more: importing - 1) }
        if let (id, d) = downloads.first {
            let offline = d.phase == .waiting || d.phase == .held
            return Activity(kind: offline ? .offline : d.phase == .verifying ? .load : .download, progress: d.fraction,
                            title: d.phase == .held ? loc("Жду Wi‑Fi") : offline ? loc("Жду интернет") : d.phase == .verifying ? loc("Проверяю модель") : loc("Скачиваю модель · \(Int(d.fraction * 100))%"),
                            subject: models.descriptor(id)?.name ?? "", more: downloads.count - 1)
        }
        if FolderSync.shared.isRunning { return Activity(kind: .sync, place: .folder, title: loc("Синхронизирую с папкой")) }
        if FolderSync.server.isRunning { return Activity(kind: .sync, place: .server, title: loc("Синхронизирую с сервером")) }
        if FolderSync.drive.isRunning { return Activity(kind: .sync, place: .drive, title: loc("Синхронизирую с Google Диском")) }
        if FolderSync.neon.isRunning { return Activity(kind: .sync, place: .base, title: loc("Синхронизирую с базой Neon")) }
        return stages.isEmpty ? nil : Activity(kind: .load, title: loc("В очереди"))
    }
}
