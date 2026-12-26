import SwiftUI

/// In the search: a number and the first question about earlier recordings.
struct FollowUpInvitation: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let open = app.openQuestions
        if let first = open.first {
            Button { app.showFollowUps = true } label: {
                HStack(spacing: 16) {
                    PixelDigits(text: "\(open.count)", cell: 6)
                    Text(QuestionTranslations.shared.shown(first.text)).font(.headline).lineLimit(3).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .glassCard(padding: 16)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(loc("\(open.count) вопросов о прошлых записях") + ". " + QuestionTranslations.shared.shown(first.text))
            .transition(.opacity)
        }
    }
}

/// One question at a time: answered in writing, by voice, or ignored. What follows from an answer comes up by itself.
struct FollowUpSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(ProcessingCenter.self) private var processing
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var speaking = false
    @State private var answered = 0
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let open = app.openQuestions
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                if open.count > 1 { PixelDigits(text: "\(open.count)", cell: 5).accessibilityLabel(loc("Осталось: \(open.count)")) }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .medium)) }
                    .buttonStyle(RingButtonStyle(size: 36)).accessibilityLabel("Закрыть").keyboardShortcut(.cancelAction)
            }
            if let q = open.first, let source = app.recording(q.recording) {
                ScrollView { card(q, source) }
                    .scrollBounceBehavior(.basedOnSize)
                    .id(q.id)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            } else {
                ending
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.paper.ignoresSafeArea())
        .animation(Theme.motion, value: open.first?.id)
        .onChange(of: open.first?.id) { text = "" }
        #if os(iOS)
        .fullScreenCover(isPresented: $speaking, onDismiss: { app.voiceReply = nil }) { RecorderView() }
        .presentationDragIndicator(.visible)
        #else
        .sheet(isPresented: $speaking, onDismiss: { app.voiceReply = nil }) { RecorderView().frame(width: 520, height: 680) }
        .frame(width: 500, height: 460)
        #endif
    }

    private func card(_ q: OpenQuestion, _ source: Recording) -> some View {
        let target = ReplyTarget(recordingID: source.id, kind: q.kind, text: q.text, sourceTitle: source.title)
        return VStack(alignment: .leading, spacing: 20) {
            Text(QuestionTranslations.shared.shown(q.text)).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            // What it is about, to remember by.
            VStack(alignment: .leading, spacing: 5) {
                Text("\(source.shownTitle) · \(RelativeAge.short(source.createdAt))").font(.caption.weight(.medium))
                Text(source.transcript?.plainText ?? "").font(.subheadline).lineLimit(4)
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 12)
            .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 2) }
            TextField("Ваш ответ", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.reading)
                .lineLimit(3...8)
                .focused($focused)
                .padding(14)
                .overlay { PixelRect.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke) }
            HStack(spacing: 10) {
                if trimmed.isEmpty {
                    Button { focused = false; app.voiceReply = target; answered += 1; speaking = true } label: { Label("Голосом", systemImage: "mic") }.buttonStyle(.ink)
                } else {
                    Button("Ответить") { focused = false; answered += 1; app.saveReply(trimmed, to: target) }
                        .buttonStyle(.ink).keyboardShortcut(.return, modifiers: .command)
                }
                Spacer(minLength: 0)
                Button("Пропустить") { app.skip(q) }.buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(1)
    }

    private var ending: some View {
        let thinking = !processing.thinking.isEmpty || FollowUpStore.shared.all.values.contains(where: \.hasUnread) && processing.isBusy
        return VStack(spacing: 18) {
            PixelCat(whole: true, asleep: !thinking).frame(width: 110)
            if thinking {
                ShimmerText(text: loc("Читаю ответ и думаю, всё ли понятно"))
            } else {
                Text("Вопросов больше нет").font(.title3.weight(.semibold))
                if answered > 0 { Text("Ответы добавлены к записям и находятся в поиске.").font(.subheadline).foregroundStyle(.secondary) }
                Button("Готово") { dismiss() }.buttonStyle(.ink).keyboardShortcut(.defaultAction)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
