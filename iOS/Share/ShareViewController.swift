import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Share → Murmur" from Telegram, WhatsApp, Voice Memos, Files…
/// Copies the audio into the shared App Group inbox; the app imports it on next launch/foreground.
/// No processing happens here: extensions have a tight memory limit.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareCard(model: model) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        host.view.backgroundColor = .clear
        addChild(host)
        view.addSubview(host.view)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.didMove(toParent: self)
        Task { await collect() }
    }

    private func collect() async {
        guard let inbox = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.app.murmeow.voice")?
            .appending(path: "Inbox", directoryHint: .isDirectory) else {
            model.state = .failed(String(localized: "Нет доступа к общей папке приложения"))
            return
        }
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)

        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        var saved = 0
        for provider in providers {
            let type = [UTType.audio, .movie, .mpeg4Audio, .fileURL, .data]
                .first { provider.hasItemConformingToTypeIdentifier($0.identifier) }
            guard let type else { continue }
            if let url = try? await copy(provider, type: type, into: inbox) {
                saved += url == nil ? 0 : 1
            }
        }
        model.state = saved > 0 ? .done(saved) : .failed(String(localized: "Не нашёл аудио в том, чем вы поделились"))
    }

    private func copy(_ provider: NSItemProvider, type: UTType, into inbox: URL) async throws -> URL? {
        try await withCheckedThrowingContinuation { cont in
            _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, error in
                guard let url else { cont.resume(returning: nil); return }
                let name = (provider.suggestedName.map { $0 + "." + url.pathExtension } ?? url.lastPathComponent)
                let dest = inbox.appending(path: UUID().uuidString.prefix(8) + "-" + name)
                do {
                    try FileManager.default.copyItem(at: url, to: dest)
                    cont.resume(returning: dest)
                } catch {
                    cont.resume(returning: nil)
                }
            }
        }
    }
}

@MainActor
@Observable
final class ShareModel {
    enum State: Equatable { case working, done(Int), failed(String) }
    var state: State = .working
}

struct ShareCard: View {
    var model: ShareModel
    var close: () -> Void

    var body: some View {
        VStack {
            Spacer()
            VStack(spacing: 14) {
                switch model.state {
                case .working:
                    ProgressView().controlSize(.large)
                    Text("Сохраняю в Murmeow…").font(.headline)
                case .done(let n):
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.green)
                        .symbolEffect(.bounce, value: n)
                    Text(n == 1 ? "Добавлено в Murmeow" : "Добавлено файлов: \(n)").font(.headline)
                    Text("Откройте Murmeow — расшифровка и анализ запустятся сами.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                case .failed(let msg):
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 44)).foregroundStyle(.orange)
                    Text(msg).font(.headline).multilineTextAlignment(.center)
                }
                if model.state != .working {
                    Button("Готово", action: close)
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular, in: .rect(cornerRadius: 34))
            .padding(16)
        }
        .task(id: model.state) {
            if case .done = model.state {
                try? await Task.sleep(for: .seconds(1.6))
                close()
            }
        }
    }
}
