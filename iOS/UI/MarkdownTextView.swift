import SwiftUI
import UIKit

extension NoteEditor {
    static func state(_ v: UITextView) -> NoteEdit { NoteEdit(v.text, v.selectedRange) }

    func focus() { view?.becomeFirstResponder() }
    func hide() { view?.endEditing(true) }

    /// The cursor goes there, and the page with it.
    func go(to i: Int) {
        guard let view else { return }
        focus()
        view.selectedRange = NSRange(location: min(i, (view.text as NSString).length), length: 0)
        // Once the keyboard has taken its room.
        Task { try? await Task.sleep(for: .milliseconds(350)); view.scrollRangeToVisible(view.selectedRange) }
    }

    /// Pictures have come from another device.
    func refreshPictures() {
        guard let v = view as? MarkdownTextView, let p = v.painter else { return }
        p.askAgain()
        p.paintAll(v)
    }

    func replace(_ r: NSRange, _ s: String, in v: UITextView) {
        guard let from = v.position(from: v.beginningOfDocument, offset: r.location), let to = v.position(from: from, offset: r.length), let t = v.textRange(from: from, to: to) else { return }
        own = (r, s)
        v.replace(t, withText: s)
        own = nil
    }

    /// Keys that were pressed just before come in while something is being replaced, and would land there: they wait for the cursor to be back.
    func waits(_ s: String, _ r: NSRange) -> Bool {
        guard let own, own.0 != r || own.1 != s else { return false }
        late += s
        return true
    }
    func typeLate(_ v: UITextView) {
        guard !late.isEmpty else { return }
        let s = late
        late = ""
        v.insertText(s)
    }

    func changed(_ v: UITextView) { v.delegate?.textViewDidChange?(v) }

    /// For the buttons over the keyboard: the way back is a shake otherwise.
    func undo() { view?.undoManager?.undo() }
}

final class MarkdownTextView: UITextView, UIGestureRecognizerDelegate {
    /// As wide as a line is pleasant to read.
    private static let column: CGFloat = 700
    var takesPicture: ((Data) -> Void)?
    weak var editor: NoteEditor?
    weak var painter: MarkdownPainter?
    private lazy var ticks = UITapGestureRecognizer(target: self, action: #selector(tapped))

    init(painter: MarkdownPainter?) {
        let storage = NSTextStorage(), layout = MarkdownLayout(), box = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        box.widthTracksTextView = true
        layout.painter = painter
        storage.addLayoutManager(layout)
        layout.addTextContainer(box)
        super.init(frame: .zero, textContainer: box)
        self.painter = painter
        storage.delegate = painter
        ticks.delegate = self
        addGestureRecognizer(ticks)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (v: MarkdownTextView, _) in v.painter?.paintAll(v) }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        let side = max(0, (bounds.width - Self.column) / 2)
        if textContainerInset.left != side { textContainerInset = UIEdgeInsets(top: 4, left: side, bottom: 60, right: side) }
        let old = textContainer.size.width
        super.layoutSubviews()
        // Tables and pictures are as wide as the page lets them.
        if let painter, textContainer.size.width != old || abs(painter.page.width - lettersWidth) > 0.5, lettersWidth > 0 { painter.paintAll(self) }
    }

    /// As high as the letters, not as the whole line with the space under it.
    override func caretRect(for position: UITextPosition) -> CGRect {
        var r = super.caretRect(for: position)
        guard painter != nil, let layout = layoutManager as? MarkdownLayout, textStorage.length > 0 else { return r }
        let i = offset(from: beginningOfDocument, to: position), isNew = i == textStorage.length && (textStorage.string as NSString).character(at: i - 1) == 10
        let at = min(i, textStorage.length - 1)
        // Beside a hidden mark stands a letter one can go by.
        var f = textStorage.attribute(.font, at: at, effectiveRange: nil) as? UIFont
        if i > 0, f.map({ $0.pointSize < 2 }) ?? true, !isNew, textStorage.attribute(.notePicture, at: at, effectiveRange: nil) == nil { f = textStorage.attribute(.font, at: i - 1, effectiveRange: nil) as? UIFont }
        if isNew || f.map({ $0.pointSize < 2 }) ?? true { f = MarkdownStyle.font(MarkdownStyle.size) }
        guard let f, r.height > f.lineHeight else { return r }
        if isNew { r.size.height = f.lineHeight; return r }
        if textStorage.attribute(.notePicture, at: at, effectiveRange: nil) != nil { return r }
        let y = layout.baseline(at) + textContainerInset.top - f.ascender
        if y >= r.minY - 1, y < r.maxY { r.origin.y = y; r.size.height = f.lineHeight }
        return r
    }

    // MARK: Boxes

    private func box(at p: CGPoint) -> Int? {
        guard painter != nil, let layout = layoutManager as? MarkdownLayout, textStorage.length > 0 else { return nil }
        let q = CGPoint(x: p.x - textContainerInset.left, y: p.y - textContainerInset.top)
        let line = (textStorage.string as NSString).lineRange(for: NSRange(location: layout.characterIndexForGlyph(at: layout.glyphIndex(for: q, in: textContainer)), length: 0))
        var out: Int?
        textStorage.enumerateAttribute(.noteBox, in: line) { v, r, stop in
            // A finger is wider than the box.
            if v != nil, layout.place(of: r).insetBy(dx: -10, dy: -4).contains(q) { out = r.location + 1; stop.pointee = true }
        }
        return out
    }

    @objc private func tapped() {
        guard let editor, let i = box(at: ticks.location(in: self)), let e = editor.now?.ticked(at: i) else { return }
        editor.apply(e)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        g === ticks ? box(at: g.location(in: self)) != nil : super.gestureRecognizerShouldBegin(g)
    }

    /// A tap on a box puts no cursor there.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { g === ticks && other is UITapGestureRecognizer }

    // MARK: Pasting

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(paste(_:)) && UIPasteboard.general.hasImages || super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let board = UIPasteboard.general
        // Copied text may bring a picture of itself along.
        if !board.hasStrings, !board.hasURLs, let d = board.image?.pngData() { takesPicture?(d); return }
        if painter != nil, selectedRange.length > 0, let s = board.string ?? board.url?.absoluteString, let e = editor?.now?.pasted(s) { editor?.apply(e); return }
        super.paste(sender)
    }

    // MARK: A keyboard on the table

    override var keyCommands: [UIKeyCommand]? {
        let all = [UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(deeper)), UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(outer)),
                   UIKeyCommand(input: "b", modifierFlags: .command, action: #selector(strong)), UIKeyCommand(input: "i", modifierFlags: .command, action: #selector(slanted))]
        for c in all { c.wantsPriorityOverSystemBehavior = true }
        return (super.keyCommands ?? []) + all
    }
    @objc private func deeper() { if let e = editor?.now?.indented(outward: false) { editor?.apply(e) } else { insertText("\t") } }
    @objc private func outer() { if let e = editor?.now?.indented(outward: true) { editor?.apply(e) } }
    @objc private func strong() { editor?.run { $0.wrapped("**") } }
    @objc private func slanted() { editor?.run { $0.wrapped("*") } }
}

extension MarkdownEditor: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextView {
        let painter = context.coordinator.painter, v = MarkdownTextView(painter: painter), base = MarkdownStyle.base(secret: secret)
        v.editor = editor
        painter?.source = source
        v.takesPicture = { [weak editor] in editor?.takesPicture?($0) }
        v.text = text
        v.delegate = context.coordinator
        v.backgroundColor = .clear
        v.textStorage.setAttributes(base, range: NSRange(location: 0, length: v.textStorage.length))
        v.typingAttributes = base
        v.tintColor = MarkdownStyle.cursor
        // The margin is a part of the lines: the marks of headings hang in it.
        v.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 60, right: 0)
        v.textContainer.lineFragmentPadding = 0
        v.keyboardDismissMode = .interactive
        v.alwaysBounceVertical = true
        // Dashes and quotes are part of the Markdown.
        v.smartDashesType = .no
        v.smartQuotesType = .no
        if secret { v.autocorrectionType = .no; v.spellCheckingType = .no; v.inlinePredictionType = .no; v.writingToolsBehavior = .none; v.autocapitalizationType = .none }
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        painter?.paint(v)
        editor.view = v
        editor.repaint = { [weak c = context.coordinator, weak v] in if let v { c?.painter?.focus(v, again: true) } }
        placeCursor(v)
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        context.coordinator.parent = self
        // `text` may be a few keystrokes old; what is stored is not. Where it differs it was changed on another device.
        guard !editor.isApplying, v.markedTextRange == nil, let now = current(), v.text != now else { return }
        if v.isFirstResponder { editor.apply(.following(NoteEditor.state(v), now)) } else {
            v.text = now
            if secret { v.textStorage.setAttributes(MarkdownStyle.base(secret: true), range: NSRange(location: 0, length: v.textStorage.length)) }
            context.coordinator.painter?.paint(v)
        }
    }
}

extension MarkdownEditor.Coordinator: UITextViewDelegate {
    func textView(_ v: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard range.length > 0 else { return nil }
        func item(_ title: String, _ symbol: String, _ act: @escaping (NoteEditor) -> Void) -> UIAction { UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in if let e = self?.parent.editor { act(e) } } }
        let own = painter == nil ? [] : [item(loc("Связать…"), "link") { $0.link() }, item(loc("Жирный"), "bold") { $0.run { $0.wrapped("**") } }, item(loc("Курсив"), "italic") { $0.run { $0.wrapped("*") } }, item(loc("Выделить"), "highlighter") { $0.run { $0.wrapped("==") } }]
        return UIMenu(children: own + suggestedActions)
    }

    func textViewDidChange(_ v: UITextView) {
        painter?.paint(v)
        changed(v)
    }

    func textViewDidChangeSelection(_ v: UITextView) {
        if painter != nil, !parent.editor.isApplying, v.isFirstResponder, v.markedTextRange == nil, let i = settled(v, v.selectedRange, from: was) {
            was = NSRange(location: i, length: 0)
            v.selectedRange = was
            return
        }
        was = v.selectedRange
        look(v)
        if !parent.editor.isApplying { painter?.look(v) }
    }

    func textViewDidBeginEditing(_ v: UITextView) { painter?.look(v) }
    func textViewDidEndEditing(_ v: UITextView) { painter?.look(v) }

    func textView(_ v: UITextView, shouldChangeTextIn range: NSRange, replacementText s: String) -> Bool {
        if parent.editor.isApplying { return !parent.editor.waits(s, range) }
        if s.isEmpty, range.length == 1, v.selectedRange == NSRange(location: NSMaxRange(range), length: 0), let e = erased(v) { parent.editor.apply(e); return false }
        return types(s, range, v)
    }
}
