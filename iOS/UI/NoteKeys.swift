import SwiftUI

/// Over the keyboard: the marks of Markdown, or what "[[" and "/" ask for.
struct NoteKeys: View {
    var editor: NoteEditor

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    if editor.ask == nil { marks } else {
                        ForEach(editor.choices) { c in Button(c.title, systemImage: c.symbol) { editor.choose(c) } }
                    }
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
        }
    }

    @ViewBuilder private var marks: some View {
        let blocks = NoteOffers.blocks
        Group {
            Button("Отменить", systemImage: "arrow.uturn.backward") { editor.undo() }
            ForEach(blocks.prefix(2), id: \.symbol) { b in Button(b.name, systemImage: b.symbol) { editor.run(b.act) } }
            Button("Вложить", systemImage: "increase.indent") { editor.run { $0.indented(outward: false) ?? $0 } }
            Button("Вынести", systemImage: "decrease.indent") { editor.run { $0.indented(outward: true) ?? $0 } }
            Button("Связать", systemImage: "link") { editor.link() }
            Menu("Картинка", systemImage: "photo") {
                Button("Из Фото…", systemImage: "photo.on.rectangle") { editor.picking = true }
                Button("Из файлов…", systemImage: "folder") { editor.importing = true }
            }
            Button("Жирный", systemImage: "bold") { editor.run { $0.wrapped("**") } }
            Button("Курсив", systemImage: "italic") { editor.run { $0.wrapped("*") } }
            Button("Выделить", systemImage: "highlighter") { editor.run { $0.wrapped("==") } }
            ForEach(blocks.dropFirst(2), id: \.symbol) { b in Button(b.name, systemImage: b.symbol) { editor.run(b.act) } }
            Button("Убрать клавиатуру", systemImage: "keyboard.chevron.compact.down") { editor.hide() }
        }
        .labelStyle(EvenIcon())
    }

    /// Icons differ in height, and the buttons with them.
    private struct EvenIcon: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            Label { configuration.title } icon: { configuration.icon.frame(width: 24, height: 20) }.labelStyle(.iconOnly)
        }
    }
}
