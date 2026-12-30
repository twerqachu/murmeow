import SwiftUI
#if os(iOS)
import UIKit
typealias NoteTextView = UITextView
#else
import AppKit
typealias NoteTextView = NSTextView
#endif

/// The text view as the buttons beside it see it.
@MainActor
@Observable
final class NoteEditor {
    @ObservationIgnored weak var view: NoteTextView?
    @ObservationIgnored var isApplying = false
    /// A picture that was pasted or dropped into the text.
    @ObservationIgnored var takesPicture: ((Data) -> Void)?
    /// A picture is to be chosen, from Photos or from the files.
    var picking = false
    var importing = false
    /// The chosen words are to lead somewhere.
    var anchoring = false
    /// The focus was switched.
    @ObservationIgnored var repaint: (() -> Void)?
    /// A link was clicked.
    @ObservationIgnored var opens: ((MarkdownSyntax.Link) -> Void)?
    var ask: NoteEdit.Ask? { didSet { if ask != oldValue { choices = ask.flatMap { offers?($0) } ?? []; chosen = 0 } } }
    /// What can be put in for "/" and "[[", for the list under the cursor.
    @ObservationIgnored var offers: ((NoteEdit.Ask) -> [NoteChoice])?
    private(set) var choices: [NoteChoice] = []
    private(set) var chosen = 0
    #if os(iOS)
    /// What is being replaced at this moment, and what was typed meanwhile.
    @ObservationIgnored var own: (NSRange, String)?
    @ObservationIgnored var late = ""
    #else
    /// Where the pictures of the note are.
    @ObservationIgnored var source: ((UUID) -> NotesStore.Source)?
    /// How high the text is, and where the cursor stands in it.
    var height: CGFloat = 40
    var caret = CGRect.zero
    /// The part of the text that can be seen.
    var seen = CGRect.zero
    /// Where the chosen words stand, when they can become a link.
    var selection: CGRect?
    /// Where the words stood when it was asked what they lead to.
    var spot = CGRect.zero
    #endif

    /// With words chosen, or in a link: asks what they are to lead to. Otherwise a note is asked for right in the text.
    func link() {
        guard let now else { return }
        if now.range.length > 0 || now.linkHere != nil { askAnchor() } else { run { $0.inserted("[[") } }
    }

    func askAnchor() {
        #if os(macOS)
        if let view = view as? MarkdownTextView, let now {
            // The address of a link folds away once the list is up: only the words count.
            let l = now.linkable
            spot = view.place(of: NSRange(location: l.range.location, length: min(l.range.length, (l.shown as NSString).length + 1)))
        }
        #endif
        anchoring = true
    }

    func choose(_ c: NoteChoice) { choices = []; c.act(self) }

    #if os(macOS)
    /// A key while the list is open. Whether it was meant for the list.
    func takes(_ s: Selector) -> Bool {
        guard !choices.isEmpty else { return false }
        switch s {
        case #selector(NSResponder.moveDown(_:)): chosen = (chosen + 1) % choices.count
        case #selector(NSResponder.moveUp(_:)): chosen = (chosen + choices.count - 1) % choices.count
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): choose(choices[chosen])
        case #selector(NSResponder.cancelOperation(_:)): choices = []
        default: return false
        }
        return true
    }
    #endif

    var now: NoteEdit? { view.map(Self.state) }

    func run(_ change: (NoteEdit) -> NoteEdit) {
        if let now { apply(change(now)) }
    }

    /// Only what differs is replaced, so that the system can undo it.
    func apply(_ e: NoteEdit) {
        guard let view else { return }
        isApplying = true
        defer {
            isApplying = false
            #if os(iOS)
            typeLate(view)
            #endif
        }
        let old = Self.state(view).text as NSString, new = e.text as NSString
        var a = 0
        while a < old.length, a < new.length, old.character(at: a) == new.character(at: a) { a += 1 }
        var b = 0
        while b < old.length - a, b < new.length - a, old.character(at: old.length - 1 - b) == new.character(at: new.length - 1 - b) { b += 1 }
        // Never through the middle of an emoji.
        if a > 0, a < old.length, UTF16.isTrailSurrogate(old.character(at: a)) { a -= 1 }
        if b > 0, UTF16.isTrailSurrogate(old.character(at: old.length - b)) { b -= 1 }
        replace(NSRange(location: a, length: old.length - b - a), new.substring(with: NSRange(location: a, length: new.length - b - a)), in: view)
        view.selectedRange = e.range
        changed(view)
    }
}

/// One line of the list under the cursor.
struct NoteChoice: Identifiable {
    var title: String
    var symbol: String
    var act: @MainActor (NoteEditor) -> Void
    var id: String { symbol + title }
}

extension NoteEdit {
    /// The same place in a text that was changed elsewhere.
    static func following(_ old: NoteEdit, _ new: String) -> NoteEdit {
        let a = old.text as NSString, b = new as NSString
        var i = 0
        while i < a.length, i < b.length, a.character(at: i) == b.character(at: i) { i += 1 }
        let change = b.length - a.length
        func moved(_ p: Int) -> Int { max(0, min(b.length, p <= i ? p : max(i, p + change))) }
        let start = moved(old.range.location)
        return NoteEdit(new, NSRange(location: start, length: max(0, moved(NSMaxRange(old.range)) - start)))
    }
}

/// Markdown as it is written.
struct MarkdownEditor {
    var text: String
    var editor: NoteEditor
    /// Nothing of a locked note goes into the keyboard's dictionary.
    var secret: Bool
    /// Where the pictures of the note are; the Mac shows them in the text.
    var source: ((UUID) -> NotesStore.Source)?
    /// The text as it is stored at this moment.
    var current: () -> String?
    var changed: (String) -> Void

    @MainActor func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    /// A new card is filled in from its first line.
    @MainActor func placeCursor(_ v: NoteTextView) {
        if secret, let first = text.components(separatedBy: "\n").first, first.hasSuffix(": ") { v.selectedRange = NSRange(location: (first as NSString).length, length: 0) }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: MarkdownEditor
        init(parent: MarkdownEditor) { self.parent = parent }
        #if os(iOS)
        /// Where the cursor stood before.
        var was = NSRange(location: 0, length: 0)
        #endif

        /// Locked notes are shown as they are: a password is no Markdown.
        lazy var painter: MarkdownPainter? = parent.secret ? nil : MarkdownPainter()

        #if os(macOS)
        /// The text view does not always tell of what was undone, and it would be lost.
        @objc func undone(_ n: Notification) {
            guard let v = parent.editor.view, v.undoManager === n.object as? UndoManager else { return }
            painter?.paint(v)
            if parent.current() != v.string { changed(v) }
        }
        #endif

        func changed(_ v: NoteTextView) {
            parent.changed(NoteEditor.state(v).text)
            look(v)
            painter?.look(v)
            #if os(macOS)
            (v as? MarkdownTextView)?.measure()
            (v as? MarkdownTextView)?.keepInMiddle()
            #endif
        }

        /// Whether the text view goes on by itself.
        func types(_ s: String, _ range: NSRange, _ v: NoteTextView) -> Bool {
            let now = NoteEdit(NoteEditor.state(v).text, range)
            if painter != nil, !v.isComposing, !isCode(range.location), let e = now.typed(s) { parent.editor.apply(e); return false }
            guard s == "\n", !isCode(range.location), let e = (parent.secret ? now.nextField() : nil) ?? now.returned() else { return true }
            parent.editor.apply(e)
            return false
        }

        /// What Backspace takes away where the marks are not to be seen.
        func erased(_ v: NoteTextView) -> NoteEdit? {
            let now = NoteEditor.state(v)
            guard painter != nil, !v.isComposing, !isCode(now.range.location) else { return nil }
            return now.erased()
        }

        /// A cursor among hidden marks goes to where it can be seen.
        func settled(_ v: NoteTextView, _ new: NSRange, from old: NSRange) -> Int? {
            isCode(new.location) ? nil : NoteEdit(NoteEditor.state(v).text, new).settled(from: old)
        }

        private func isCode(_ i: Int) -> Bool {
            painter?.isCode(at: i) ?? false
        }

        func look(_ v: NoteTextView) {
            let ask = NoteEditor.state(v).ask, editor = parent.editor
            // Not while the page is being laid out.
            if editor.ask != ask { Task { editor.ask = ask } }
            #if os(macOS)
            if let place = switch ask { case .link(_, let r)?, .command(_, let r)?: r; case nil: nil }, let v = v as? MarkdownTextView {
                let caret = v.place(of: place), seen = v.visibleRect
                Task { (editor.caret, editor.seen) = (caret, seen) }
            }
            #endif
        }
    }
}

extension View {
    func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}
