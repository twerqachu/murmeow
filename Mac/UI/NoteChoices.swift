import SwiftUI

/// Over the chosen words.
struct LinkOffer: View {
    var editor: NoteEditor

    var body: some View {
        if let r = editor.selection, !editor.anchoring {
            Button("Связать", systemImage: "link") { editor.link() }
                .buttonStyle(.bordered)
                // Text runs under it.
                .background(Theme.paper, in: .rect(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
                .fixedSize()
                .help("С человеком, блокнотом, записью или заметкой")
                .offset(x: max(0, min(r.minX, 520)), y: r.minY - 32)
                .transition(.opacity)
        }
    }
}

/// The list under the cursor: arrows choose, Return takes, Escape closes.
struct NoteChoices: View {
    var editor: NoteEditor
    private static let row: CGFloat = 28, width: CGFloat = 250, most = 8

    var body: some View {
        if !editor.choices.isEmpty {
            let height = CGFloat(min(editor.choices.count, Self.most)) * Self.row + 10
            // Above the line where there is no room below.
            let below = editor.caret.maxY + height + 8 < editor.seen.maxY || editor.caret.minY - height < editor.seen.minY
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(editor.choices.enumerated()), id: \.element.id) { i, c in
                            Button { editor.choose(c) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: c.symbol).frame(width: 18).foregroundStyle(.secondary)
                                    Text(verbatim: c.title).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8)
                                .frame(height: Self.row)
                                .background(i == editor.chosen ? Color.primary.opacity(0.12) : .clear, in: .rect(cornerRadius: 6, style: .continuous))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .id(i)
                        }
                    }
                    .padding(5)
                }
                .scrollIndicators(.never)
                .onChange(of: editor.chosen) { _, i in reader.scrollTo(i) }
            }
            .frame(width: Self.width, height: height)
            .background(.regularMaterial, in: .rect(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.outline, lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
            .offset(x: max(0, min(editor.caret.minX - 14, 664 - Self.width)), y: below ? editor.caret.maxY + 4 : editor.caret.minY - height - 4)
        }
    }
}
