import SwiftUI
import UniformTypeIdentifiers

/// Locks the notes when the app goes away, and covers them in the app switcher.
private struct NotesGuard: ViewModifier {
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .coversSecrets()
            #if os(iOS)
            .onChange(of: phase) { _, now in
                if now == .background { NotesStore.shared.lock() } else if now == .inactive { NotesStore.shared.flush() }
            }
            #else
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in NotesStore.shared.lock() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in NotesStore.shared.lock() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in NotesStore.shared.lock() }
            .onReceive(DistributedNotificationCenter.default().publisher(for: .init("com.apple.screenIsLocked"))) { _ in NotesStore.shared.lock() }
            // A Mac app stays open for days: five minutes in another app are enough.
            .task(id: phase) {
                guard phase != .active else { return }
                NotesStore.shared.flush()
                try? await Task.sleep(for: .seconds(300))
                if !Task.isCancelled { NotesStore.shared.lock() }
            }
            #endif
    }
}

private struct SecretsCover: ViewModifier {
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        #if os(macOS)
        // Beside another window the note is there to be read.
        content
        #else
        content.overlay {
            if phase != .active, NotesStore.shared.isOpen {
                ZStack { Theme.paper; PixelCat(whole: true, asleep: true).frame(width: 88) }
                    .ignoresSafeArea()
                    .transaction { $0.animation = nil }
            }
        }
        #endif
    }
}

extension View {
    func guardsNotes() -> some View { modifier(NotesGuard()) }
    /// A sheet lies over what covers the page, so it needs a cover of its own.
    func coversSecrets() -> some View { modifier(SecretsCover()) }
}

/// Opens the vault, and shows what has to be shown on the way: the recovery code of a new one, or the question for it.
@MainActor
@Observable
final class VaultDoor {
    struct Code: Identifiable { let text: String; var id: String { text } }
    var code: Code?
    var asksCode = false
    var error: String?
    private(set) var isBusy = false
    @ObservationIgnored private var after: (() -> Void)?

    /// `then` runs once the notes are open.
    func open(then: @escaping () -> Void = {}) {
        let store = NotesStore.shared
        if store.isOpen { then(); return }
        guard !isBusy else { return }
        after = then
        run {
            if store.vault == nil { self.code = Code(text: try await store.setUp()) } else {
                do { try await store.open() } catch NoteVault.Failure.needsCode { self.asksCode = true; return }
                self.proceed()
            }
        }
    }

    /// Notes locked on another device before the two met.
    func askForOther() { error = nil; asksCode = true }

    func recover(_ text: String) {
        run {
            try await NotesStore.shared.recover(text)
            self.asksCode = false
            self.proceed()
        }
    }

    func proceed() {
        guard NotesStore.shared.isOpen else { return }
        after?()
        after = nil
    }

    func run(_ work: @escaping () async throws -> Void) {
        isBusy = true
        error = nil
        Task {
            do { try await work() } catch { self.error = error as? NoteVault.Failure == .cancelled ? nil : error.localizedDescription }
            isBusy = false
        }
    }
}

private struct DoorSheets: ViewModifier {
    @Bindable var door: VaultDoor

    func body(content: Content) -> some View {
        content
            .sheet(item: $door.code, onDismiss: door.proceed) { RecoveryCodeSheet(code: $0.text) }
            .sheet(isPresented: $door.asksCode) { RecoverSheet(door: door) }
            .alert(door.error ?? "", isPresented: Binding(get: { door.error != nil && !door.asksCode }, set: { if !$0 { door.error = nil } })) { Button("Понятно") {} }
    }
}

extension View {
    func opensVault(_ door: VaultDoor) -> some View { modifier(DoorSheets(door: door)) }
}

/// Shown once, right after the vault is made or gets a new code.
private struct RecoveryCodeSheet: View {
    var code: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Код восстановления").font(.title2.weight(.semibold))
                    Text("Здесь закрытые заметки открываются по Face ID, Touch ID или паролю. На других устройствах, на новом телефоне или если вы отключите код-пароль, понадобится этот код. Без него заметки не вернуть: у нас его нет.")
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                let parts = code.split(separator: "-").map(String.init)
                Grid(horizontalSpacing: 18, verticalSpacing: 12) {
                    ForEach([0, 4], id: \.self) { row in
                        GridRow { ForEach(0..<4, id: \.self) { Text(verbatim: parts[row + $0]) } }
                    }
                }
                .font(.title3.weight(.medium))
                .fontDesign(.monospaced)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .glassCard()
                .accessibilityElement(children: .combine)
                Text("Запишите его на бумаге или положите в менеджер паролей, но не в сами заметки.").font(.subheadline).foregroundStyle(.secondary)
                Button(copied ? "Скопировано на две минуты" : "Скопировать") { Secrets.copy(code, for: 120); copied = true }.buttonStyle(.bordered)
                Button { NotesStore.shared.codeIsSaved(); dismiss() } label: { Text("Код сохранён").frame(maxWidth: .infinity) }.buttonStyle(.ink).controlSize(.large)
                Button("Позже") { dismiss() }.buttonStyle(.plain).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            .padding(28)
        }
        .background(Theme.paper)
        #if os(macOS)
        .frame(width: 480, height: 520)
        #endif
        .interactiveDismissDisabled()
        .coversSecrets()
    }
}

private struct RecoverSheet: View {
    var door: VaultDoor
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Введите код восстановления").font(.title2.weight(.semibold))
            Text("На этом устройстве нет ключа от закрытых заметок. Код восстановления показывался там, где вы их включили или меняли код; новый можно сделать в настройках того устройства.").foregroundStyle(.secondary)
            TextField("XXXX-XXXX-…", text: $code, axis: .vertical)
                .fontDesign(.monospaced)
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                #else
                .textFieldStyle(.plain)
                #endif
                .autocorrectionDisabled()
                .padding(12)
                .overlay { Theme.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke) }
            if let e = door.error { Text(e).font(.subheadline) }
            HStack {
                Button("Открыть") { door.recover(code) }.buttonStyle(.ink).disabled(NoteVault.tidy(code) == nil || door.isBusy)
                Button("Отмена") { door.asksCode = false; door.error = nil }.buttonStyle(.bordered)
            }
            Spacer(minLength: 0)
        }
        .padding(28)
        .background(Theme.paper)
        #if os(macOS)
        .frame(width: 440, height: 320)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}

enum Secrets {
    /// Not handed to the user's other devices, and gone from the clipboard after a while.
    static func copy(_ s: String, for seconds: TimeInterval = 60) {
        #if os(iOS)
        UIPasteboard.general.setItems([[UTType.plainText.identifier: s]], options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(seconds)])
        #else
        let p = NSPasteboard.general
        p.prepareForNewContents(with: .currentHostOnly)
        p.setString(s, forType: .string)
        // Clipboard managers leave out what is marked so.
        p.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        let mark = p.changeCount
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            if p.changeCount == mark { p.clearContents() }
        }
        #endif
    }

    /// A link is meant to go elsewhere, so it stays.
    static func copy(link: URL) {
        #if os(iOS)
        UIPasteboard.general.url = link
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.absoluteString, forType: .string)
        #endif
    }
}

struct VaultSettings: View {
    @State private var door = VaultDoor()
    @State private var replacing = false

    var body: some View {
        let store = NotesStore.shared
        Form {
            Section {
                if store.vault == nil {
                    Button("Включить") { door.open() }
                } else {
                    LabeledContent("Закрытых заметок", value: "\(store.locked.count)")
                    if store.isOpen { Button("Закрыть сейчас") { store.lock() } } else { Button("Открыть") { door.open() } }
                }
            } footer: {
                Text("Шифр AES-256, ключ хранится на этом устройстве за Face ID, Touch ID или паролем. На iPhone заметки закрываются, как только вы выходите из Murmeow, на Mac — через пять минут в другой программе или с блокировкой экрана. На другие устройства они уходят только зашифрованными и открываются там кодом восстановления. В поиске по записям и в анализе не участвуют.")
            }
            if store.vault != nil {
                Section {
                    Button("Новый код восстановления") { door.open { replacing = true } }
                } footer: {
                    Text("Заметки получат новый ключ, и старый код их больше не откроет. На других устройствах понадобится новый код. Копии, снятые с заметок раньше, старый код по-прежнему открывает.")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background { AuroraBackground() }
        .navigationTitle("Закрытые заметки")
        .opensVault(door)
        .confirmationDialog("Заменить код восстановления?", isPresented: $replacing, titleVisibility: .visible) {
            Button("Заменить") { door.run { door.code = .init(text: try store.newCode()) } }
        } message: {
            Text("Заметки получат новый ключ, и старый код их больше не откроет. На других устройствах понадобится новый код. Копии, снятые с заметок раньше, старый код по-прежнему открывает.")
        }
    }
}
