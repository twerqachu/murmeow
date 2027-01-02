import SwiftUI

/// Answer to a task or follow-up, typed or spoken. The answer becomes a recording of its own.
struct ReplySheet: View {
    var target: ReplyTarget
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let source = app.recording(target.recordingID)
        let state = source?.state(target.kind, target.text) ?? ItemState()
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(QuestionTranslations.shared.shown(target))
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(target.sourceTitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            TextField(target.kind == .context ? loc("Кто это был, что было до и после, что понято не так") : loc("Ваш ответ"), text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.reading)
                .lineLimit(3...8)
                .focused($focused)
                .padding(14)
                .overlay { Theme.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke) }
            HStack(spacing: 10) {
                Button {
                    // The recorder opens once this sheet is gone (see RootView).
                    app.voiceReply = target
                    dismiss()
                } label: { Label("Голосом", systemImage: "mic") }
                    .buttonStyle(.bordered)
                Spacer()
                Button(target.kind == .context ? loc("Добавить") : loc("Ответить")) {
                    app.saveReply(trimmed, to: target)
                    dismiss()
                }
                .buttonStyle(.ink)
                .disabled(trimmed.isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
            }
            if target.kind == .context { Text("Murmeow перечитает запись вместе с этим и перепишет содержание.").font(.caption).foregroundStyle(.secondary) }
            // A question about the past has nothing to be done.
            if target.kind != .memory, target.kind != .context { Button(state.done ? "Вернуть в список" : "Уже сделано", systemImage: state.done ? "arrow.uturn.backward" : "checkmark") {
                guard let source else { return }
                withAnimation(Theme.motion) { source.updateState(target.kind, target.text) { $0.done = !state.done; $0.replyID = nil } }
                FeedbackLog.log(target.kind, target.text, state.done ? .undone : .done, recording: source)
                dismiss()
            }
            .buttonStyle(.bordered) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.paper.ignoresSafeArea())
        .onAppear { focused = true }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(width: 460, height: 330)
        #endif
    }
}
