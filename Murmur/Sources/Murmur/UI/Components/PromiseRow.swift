import SwiftUI

/// Opens everything known about a person.
struct PersonRef: Hashable { var name: String }

/// One promise: the words, a button that plays them, and until when. Tap for what to do with it,
/// swipe right if it is one, left if it isn't.
struct PromiseRow: View {
    @Environment(AppModel.self) private var app
    @Environment(AudioPlayer.self) private var player
    var recording: Recording
    var promise: Promise
    /// Off on the person's own page.
    var showsPerson = true
    @State private var asking = false

    var body: some View {
        let state = recording.state(promise)
        SwipeToRate(rating: state.rating, yes: (loc("Верно"), "checkmark.circle"), no: (loc("Не обещание"), "xmark.circle"), rate: rate) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if let start = promise.start, recording.hasAudio { play(from: start) }
                VStack(alignment: .leading, spacing: 4) {
                    if showsPerson { Text(promise.who).font(.caption).foregroundStyle(.secondary) }
                    Text(promise.text)
                        .font(.reading)
                        .foregroundStyle(state.done || state.rating == -1 ? .secondary : .primary)
                        .strikethrough(state.rating == -1)
                        .lineSpacing(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    note(state)
                }
                Spacer(minLength: 0)
                if state.rating == 1, !state.done {
                    Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Подтверждено")
                }
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture { asking = true }
            .accessibilityElement(children: .contain)
        }
        .confirmationDialog(promise.text, isPresented: $asking, titleVisibility: .visible) {
            actions(state)
            Button("Отмена", role: .cancel) {}
        }
        .contextMenu { actions(state) }
        .accessibilityAction(named: "Верно") { rate(1) }
        .accessibilityAction(named: "Не обещание") { rate(-1) }
        .accessibilityAction(named: "Действия") { asking = true }
    }

    @ViewBuilder
    private func note(_ state: ItemState) -> some View {
        if state.done {
            Text("Выполнено").font(.caption).foregroundStyle(.secondary)
        } else if let due = promise.due {
            Text(DueDate.label(due).capitalizedFirst)
                .font(.caption.weight(DueDate.days(due) < 0 ? .semibold : .regular))
                .foregroundStyle(DueDate.days(due) <= 0 ? .primary : .secondary)
        }
    }

    private func play(from start: Double) -> some View {
        let on = player.clipID == promise.id
        return Button {
            if on { player.pause() } else { player.playClip(recording.audioURL, id: promise.id, from: start, to: promise.end ?? start + 8) }
        } label: {
            Image(systemName: on ? "stop.fill" : "play.fill")
                .font(.system(size: 10))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 30, height: 30)
                .overlay(PixelRect.round.strokeBorder(on ? Theme.ink : Theme.outline, lineWidth: Theme.stroke))
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
        .accessibilityLabel(on ? "Остановить" : "Послушать обещание")
    }

    @ViewBuilder
    private func actions(_ state: ItemState) -> some View {
        Button(state.done ? "Ещё не выполнено" : "Выполнено") {
            withAnimation(Theme.motion) { recording.updateState(promise) { $0.done = !state.done } }
            FeedbackLog.log(.promise, promise.text, state.done ? .undone : .done, recording: recording)
        }
        if !state.done, state.rating != -1, !ReminderStore.shared.isOn(promise: promise.id) { Button("Напомнить…") { app.reminders.ask(about: promise, in: recording) } }
        Button(promise.mine ? "Наоборот, обещали мне" : "Наоборот, это обещание моё") { app.flip(promise, in: recording) }
        Button(state.rating == -1 ? "Всё-таки обещание" : "Это не обещание") { rate(-1) }
    }

    /// Rating the same way twice takes the rating back.
    private func rate(_ value: Int) {
        let same = recording.state(promise).rating == value
        withAnimation(Theme.motion) { recording.updateState(promise) { $0.rating = same ? nil : value } }
        if !same { FeedbackLog.log(.promise, promise.text, value > 0 ? .useful : .notUseful, recording: recording, context: promise.mine ? "mine" : "theirs") }
        UserDefaults.standard.set(true, forKey: Prefs.knowsSwipes)
    }
}

/// "Чей это голос?": without it nobody knows who "я" is in a voice message.
struct SpeakerPicker: View {
    @Environment(AppModel.self) private var app
    var recording: Recording
    var done: () -> Void = {}
    @State private var name = ""

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Чей это голос?").font(.title3.weight(.semibold))
                if app.askingSpeaker != nil { Text(recording.title).font(.subheadline).lineLimit(1) }
                Text("Так Murmeow поймёт, кто кому что обещал").font(.subheadline).foregroundStyle(.secondary)
            }
            FlowLayout(spacing: 8) {
                choice(loc("Мой"), .me)
                ForEach(app.people.prefix(8), id: \.self) { choice($0, .person($0)) }
                choice(loc("Несколько человек"), .several)
            }
            HStack(spacing: 10) {
                TextField("Другое имя", text: $name)
                    .textFieldStyle(.plain)
                    .font(.reading)
                    .padding(12)
                    .overlay { PixelRect.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke) }
                    .onSubmit { if !trimmed.isEmpty { pick(.person(trimmed)) } }
                if !trimmed.isEmpty {
                    Button("Готово") { pick(.person(trimmed)) }.buttonStyle(.ink)
                }
            }
        }
        .animation(Theme.motion, value: trimmed.isEmpty)
    }

    private func choice(_ title: String, _ s: Speaker) -> some View {
        let on = recording.speaker == s
        return Button { pick(s) } label: {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .foregroundStyle(on ? Theme.paper : Theme.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(on ? Theme.ink : .clear, in: PixelRect.pill)
                .overlay(PixelRect.pill.strokeBorder(on ? .clear : Theme.outline, lineWidth: Theme.stroke))
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func pick(_ s: Speaker) {
        withAnimation(Theme.motion) { app.setSpeaker(s, for: recording) }
        done()
    }
}

struct SpeakerSheet: View {
    var recording: Recording
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView { SpeakerPicker(recording: recording) { dismiss() }.padding(24) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.paper.ignoresSafeArea())
            #if os(iOS)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            #else
            .frame(width: 460, height: 300)
            #endif
    }
}
