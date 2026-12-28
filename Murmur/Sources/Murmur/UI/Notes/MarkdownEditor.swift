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
    @ObservationIgnored fileprivate(set) var isApplying = false
    /// A picture that was pasted or dropped into the text.
    @ObservationIgnored var takesPicture: ((Data) -> Void)?
    /// A link was clicked with Command.
    @ObservationIgnored var opens: ((MarkdownSyntax.Link) -> Void)?
    var ask: NoteEdit.Ask?

    var now: NoteEdit? { view.map(Self.state) }

    func run(_ change: (NoteEdit) -> NoteEdit) {
        if let now { apply(change(now)) }
    }

    /// Only what differs is replaced, so that the system can undo it.
    func apply(_ e: NoteEdit) {
        guard let view else { return }
        isApplying = true
        defer { isApplying = false }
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

/// Markdown as it is written.
struct MarkdownEditor {
    var text: String
    var editor: NoteEditor
    /// Nothing of a locked note goes into the keyboard's dictionary.
    var secret: Bool
    /// The text as it is stored at this moment.
    var current: () -> String?
    var changed: (String) -> Void

    @MainActor func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    /// A new card is filled in from its first line.
    @MainActor private func placeCursor(_ v: NoteTextView) {
        if secret, let first = text.components(separatedBy: "\n").first, first.hasSuffix(": ") { v.selectedRange = NSRange(location: (first as NSString).length, length: 0) }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: MarkdownEditor
        init(parent: MarkdownEditor) { self.parent = parent }

        #if os(macOS)
        /// Locked notes are shown as they are: a password is no Markdown.
        fileprivate lazy var painter: MarkdownPainter? = parent.secret ? nil : MarkdownPainter()

        /// The text view does not always tell of what was undone, and it would be lost.
        @objc fileprivate func undone(_ n: Notification) {
            guard let v = parent.editor.view, v.undoManager === n.object as? UndoManager else { return }
            painter?.paint(v)
            if parent.current() != v.string { changed(v) }
        }
        #endif

        fileprivate func changed(_ v: NoteTextView) {
            parent.changed(NoteEditor.state(v).text)
            look(v)
        }

        /// Whether the text view goes on by itself.
        fileprivate func types(_ s: String, _ range: NSRange, _ v: NoteTextView) -> Bool {
            let now = NoteEdit(NoteEditor.state(v).text, range)
            guard s == "\n", !isCode(range.location), let e = (parent.secret ? now.nextField() : nil) ?? now.returned() else { return true }
            parent.editor.apply(e)
            return false
        }

        private func isCode(_ i: Int) -> Bool {
            #if os(macOS)
            painter?.isCode(at: i) ?? false
            #else
            false
            #endif
        }

        fileprivate func look(_ v: NoteTextView) {
            let ask = NoteEditor.state(v).ask, editor = parent.editor
            // Not while the page is being laid out.
            if editor.ask != ask { Task { editor.ask = ask } }
        }
    }
}

#if os(iOS)
extension NoteEditor {
    fileprivate static func state(_ v: UITextView) -> NoteEdit { NoteEdit(v.text, v.selectedRange) }

    func focus() { view?.becomeFirstResponder() }
    func hide() { view?.endEditing(true) }

    private func replace(_ r: NSRange, _ s: String, in v: UITextView) {
        if let from = v.position(from: v.beginningOfDocument, offset: r.location), let to = v.position(from: from, offset: r.length), let t = v.textRange(from: from, to: to) { v.replace(t, withText: s) }
    }

    private func changed(_ v: UITextView) { v.delegate?.textViewDidChange?(v) }
}

private final class PictureTextView: UITextView {
    var takesPicture: ((Data) -> Void)?

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(paste(_:)) && UIPasteboard.general.hasImages || super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        // Copied text may bring a picture of itself along.
        guard !UIPasteboard.general.hasStrings, let d = UIPasteboard.general.image?.pngData() else { return super.paste(sender) }
        takesPicture?(d)
    }
}

extension MarkdownEditor: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextView {
        let v = PictureTextView()
        v.takesPicture = { [weak editor] in editor?.takesPicture?($0) }
        v.delegate = context.coordinator
        v.text = text
        v.backgroundColor = .clear
        v.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 15, weight: .regular))
        v.adjustsFontForContentSizeCategory = true
        v.textContainerInset = UIEdgeInsets(top: 4, left: 28, bottom: 40, right: 28)
        v.textContainer.lineFragmentPadding = 0
        v.keyboardDismissMode = .interactive
        v.alwaysBounceVertical = true
        // Dashes and quotes are part of the Markdown.
        v.smartDashesType = .no
        v.smartQuotesType = .no
        if secret { v.autocorrectionType = .no; v.spellCheckingType = .no; v.inlinePredictionType = .no; v.writingToolsBehavior = .none; v.autocapitalizationType = .none }
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editor.view = v
        placeCursor(v)
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        context.coordinator.parent = self
        // SwiftUI may bring a text that is a few keystrokes old: while the text is typed here, the view knows better.
        guard !v.isFirstResponder, !editor.isApplying, let now = current(), v.text != now else { return }
        v.text = now
    }
}

extension MarkdownEditor.Coordinator: UITextViewDelegate {
    func textViewDidChange(_ v: UITextView) { changed(v) }
    func textViewDidChangeSelection(_ v: UITextView) { look(v) }
    func textView(_ v: UITextView, shouldChangeTextIn range: NSRange, replacementText s: String) -> Bool { types(s, range, v) }
}
#else
extension NoteEditor {
    fileprivate static func state(_ v: NSTextView) -> NoteEdit { NoteEdit(v.string, v.selectedRange()) }

    func focus() { if let view { view.window?.makeFirstResponder(view) } }

    private func replace(_ r: NSRange, _ s: String, in v: NSTextView) { v.insertText(s, replacementRange: r) }
    /// `insertText` has told the delegate, but before the cursor was put where it belongs.
    private func changed(_ v: NSTextView) { (v.delegate as? MarkdownEditor.Coordinator)?.changed(v) }
}

private final class MarkdownTextView: NSTextView {
    var takesPicture: ((Data) -> Void)?
    weak var editor: NoteEditor?
    private static let column: CGFloat = 680

    /// Long lines are hard to read: in a wide window the text keeps to the column the title and the page keep to.
    override func setFrameSize(_ size: NSSize) {
        let side = max(28, (size.width - Self.column) / 2 + 28)
        if textContainerInset.width != side { textContainerInset = NSSize(width: side, height: 8) }
        super.setFrameSize(size)
    }

    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 1, let i = character(at: e) {
            let keys = e.modifierFlags.intersection([.command, .shift, .option, .control])
            if keys == .command, let l = MarkdownSyntax.link(in: string, at: i) { editor?.opens?(l); return }
            if keys.isEmpty, let editor, let done = editor.now?.ticked(at: i) { editor.apply(done); return }
        }
        super.mouseDown(with: e)
    }

    /// Right under the pointer; nil over empty space.
    private func character(at e: NSEvent) -> Int? {
        guard let layoutManager, let textContainer, !string.isEmpty else { return nil }
        var p = convert(e.locationInWindow, from: nil)
        p.x -= textContainerOrigin.x
        p.y -= textContainerOrigin.y
        let g = layoutManager.glyphIndex(for: p, in: textContainer)
        return layoutManager.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: textContainer).contains(p) ? layoutManager.characterIndexForGlyph(at: g) : nil
    }

    private func picture(_ p: NSPasteboard) -> Data? {
        guard p.string(forType: .string) == nil || p.canReadObject(forClasses: [NSURL.self], options: [.urlReadingContentsConformToTypes: ["public.image"]]) else { return nil }
        if let u = p.readObjects(forClasses: [NSURL.self], options: [.urlReadingContentsConformToTypes: ["public.image"], .urlReadingFileURLsOnly: true])?.first as? URL { return try? Data(contentsOf: u) }
        return p.data(forType: .png) ?? p.data(forType: .tiff)
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { super.readablePasteboardTypes + [.png, .tiff, .fileURL] }

    override func paste(_ sender: Any?) {
        if let d = picture(.general) { takesPicture?(d) } else { pasteAsPlainText(sender) }
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let d = picture(sender.draggingPasteboard) else { return super.performDragOperation(sender) }
        takesPicture?(d)
        return true
    }
}

extension MarkdownEditor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSScrollView {
        let v = MarkdownTextView(usingTextLayoutManager: false)
        v.editor = editor
        v.textStorage?.delegate = context.coordinator.painter
        v.takesPicture = { [weak editor] in editor?.takesPicture?($0) }
        v.string = text
        v.delegate = context.coordinator
        v.isRichText = false
        v.allowsUndo = true
        v.usesFindBar = true
        v.drawsBackground = false
        v.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        v.textColor = .labelColor
        v.textContainer?.lineFragmentPadding = 0
        v.isVerticallyResizable = true
        v.autoresizingMask = .width
        v.textContainer?.widthTracksTextView = true
        v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        // Dashes and quotes are part of the Markdown.
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        if secret {
            v.isContinuousSpellCheckingEnabled = false
            v.isGrammarCheckingEnabled = false
            v.isAutomaticSpellingCorrectionEnabled = false
            v.isAutomaticTextCompletionEnabled = false
            v.isAutomaticDataDetectionEnabled = false
            v.inlinePredictionType = .no
            v.writingToolsBehavior = .none
        }
        if let p = context.coordinator.painter { v.typingAttributes = MarkdownStyle.base; p.paint(v) }
        let s = NSScrollView()
        s.drawsBackground = false
        s.hasVerticalScroller = true
        s.documentView = v
        editor.view = v
        placeCursor(v)
        for n in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.undone), name: n, object: nil)
        }
        return s
    }

    func updateNSView(_ s: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let v = s.documentView as? NSTextView, v.window?.firstResponder !== v, !editor.isApplying, let now = current(), v.string != now else { return }
        v.string = now
        context.coordinator.painter?.paint(v)
    }
}

extension MarkdownEditor.Coordinator: NSTextViewDelegate {
    func textDidChange(_ n: Notification) {
        guard let v = n.object as? NSTextView else { return }
        painter?.paint(v)
        if !parent.editor.isApplying { changed(v) }
    }

    func textView(_ v: NSTextView, doCommandBy s: Selector) -> Bool {
        let back = s == #selector(NSResponder.insertBacktab(_:))
        guard !v.hasMarkedText(), back || s == #selector(NSResponder.insertTab(_:)), let e = parent.editor.now?.indented(outward: back) else { return false }
        parent.editor.apply(e)
        return true
    }

    func textViewDidChangeSelection(_ n: Notification) { if let v = n.object as? NSTextView { look(v) } }
    func textView(_ v: NSTextView, shouldChangeTextIn range: NSRange, replacementString s: String?) -> Bool { parent.editor.isApplying || types(s ?? "", range, v) }
}
#endif

extension View {
    func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}
