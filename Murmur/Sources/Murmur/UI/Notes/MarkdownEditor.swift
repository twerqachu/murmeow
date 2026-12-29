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
    /// A picture is to be chosen, from Photos or from the files.
    var picking = false
    var importing = false
    /// The chosen words are to lead somewhere.
    var anchoring = false
    /// The focus was switched.
    @ObservationIgnored fileprivate(set) var repaint: (() -> Void)?
    /// A link was clicked.
    @ObservationIgnored var opens: ((MarkdownSyntax.Link) -> Void)?
    var ask: NoteEdit.Ask? { didSet { if ask != oldValue { choices = ask.flatMap { offers?($0) } ?? []; chosen = 0 } } }
    /// What can be put in for "/" and "[[", for the list under the cursor.
    @ObservationIgnored var offers: ((NoteEdit.Ask) -> [NoteChoice])?
    private(set) var choices: [NoteChoice] = []
    private(set) var chosen = 0
    #if os(macOS)
    /// Where the pictures of the note are.
    @ObservationIgnored fileprivate(set) var source: ((UUID) -> NotesStore.Source)?
    /// How high the text is, and where the cursor stands in it.
    fileprivate(set) var height: CGFloat = 40
    fileprivate(set) var caret = CGRect.zero
    /// The part of the text that can be seen.
    fileprivate(set) var seen = CGRect.zero
    /// Where the chosen words stand, when they can become a link.
    fileprivate(set) var selection: CGRect?
    /// Where the words stood when it was asked what they lead to.
    fileprivate(set) var spot = CGRect.zero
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
    fileprivate func takes(_ s: Selector) -> Bool {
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
    @MainActor private func placeCursor(_ v: NoteTextView) {
        if secret, let first = text.components(separatedBy: "\n").first, first.hasSuffix(": ") { v.selectedRange = NSRange(location: (first as NSString).length, length: 0) }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: MarkdownEditor
        init(parent: MarkdownEditor) { self.parent = parent }

        /// Locked notes are shown as they are: a password is no Markdown.
        fileprivate lazy var painter: MarkdownPainter? = parent.secret ? nil : MarkdownPainter()

        #if os(macOS)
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
            #if os(macOS)
            painter?.look(v)
            (v as? MarkdownTextView)?.measure()
            (v as? MarkdownTextView)?.keepInMiddle()
            #else
            painter?.paint(v, again: true)
            #endif
        }

        /// Whether the text view goes on by itself.
        fileprivate func types(_ s: String, _ range: NSRange, _ v: NoteTextView) -> Bool {
            let now = NoteEdit(NoteEditor.state(v).text, range)
            guard s == "\n", !isCode(range.location), let e = (parent.secret ? now.nextField() : nil) ?? now.returned() else { return true }
            parent.editor.apply(e)
            return false
        }

        private func isCode(_ i: Int) -> Bool {
            painter?.isCode(at: i) ?? false
        }

        fileprivate func look(_ v: NoteTextView) {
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
        v.textStorage.setAttributes(MarkdownPainter.base, range: NSRange(location: 0, length: v.textStorage.length))
        v.typingAttributes = MarkdownPainter.base
        v.adjustsFontForContentSizeCategory = true
        v.tintColor = MarkdownPainter.cursor
        // The margin is a part of the lines: the marks of headings hang in it.
        v.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 40, right: MarkdownPainter.margin)
        v.textContainer.lineFragmentPadding = 0
        v.keyboardDismissMode = .interactive
        v.alwaysBounceVertical = true
        // Dashes and quotes are part of the Markdown.
        v.smartDashesType = .no
        v.smartQuotesType = .no
        if secret { v.autocorrectionType = .no; v.spellCheckingType = .no; v.inlinePredictionType = .no; v.writingToolsBehavior = .none; v.autocapitalizationType = .none }
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.painter?.paint(v, again: true)
        editor.view = v
        editor.repaint = { [weak c = context.coordinator, weak v] in if let v { c?.painter?.paint(v, again: true) } }
        placeCursor(v)
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        context.coordinator.parent = self
        // `text` may be a few keystrokes old; what is stored is not. Where it differs it was changed on another device.
        guard !editor.isApplying, v.markedTextRange == nil, let now = current(), v.text != now else { return }
        if v.isFirstResponder { editor.apply(.following(NoteEditor.state(v), now)) } else { v.text = now; context.coordinator.painter?.paint(v, again: true) }
    }
}

extension MarkdownEditor.Coordinator: UITextViewDelegate {
    func textView(_ v: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard range.length > 0 else { return nil }
        return UIMenu(children: [UIAction(title: loc("Связать…"), image: UIImage(systemName: "link")) { [weak self] _ in self?.parent.editor.link() }] + suggestedActions)
    }

    func textViewDidChange(_ v: UITextView) { changed(v) }
    func textViewDidChangeSelection(_ v: UITextView) {
        look(v)
        if !parent.editor.isApplying { painter?.paint(v, again: false) }
    }
    func textViewDidBeginEditing(_ v: UITextView) { painter?.paint(v, again: false) }
    func textViewDidEndEditing(_ v: UITextView) { painter?.paint(v, again: false) }
    func textView(_ v: UITextView, shouldChangeTextIn range: NSRange, replacementText s: String) -> Bool { types(s, range, v) }
}
#else
extension NoteEditor {
    fileprivate static func state(_ v: NSTextView) -> NoteEdit { NoteEdit(v.string, v.selectedRange()) }

    func focus() { if let view { view.window?.makeFirstResponder(view) } }

    /// Pictures have come from another device.
    func refreshPictures() {
        guard let v = view as? MarkdownTextView, let p = v.painter else { return }
        p.askAgain()
        p.paintAll(v)
        v.measure()
    }

    /// The cursor goes there, and the page with it.
    func go(to i: Int) {
        guard let view else { return }
        focus()
        view.setSelectedRange(NSRange(location: min(i, (view.string as NSString).length), length: 0))
        view.scrollRangeToVisible(view.selectedRange())
    }

    private func replace(_ r: NSRange, _ s: String, in v: NSTextView) { v.insertText(s, replacementRange: r) }
    /// `insertText` has told the delegate, but before the cursor was put where it belongs.
    private func changed(_ v: NSTextView) { (v.delegate as? MarkdownEditor.Coordinator)?.changed(v) }
}

final class MarkdownTextView: NSTextView {
    var takesPicture: ((Data) -> Void)?
    weak var editor: NoteEditor?
    weak var painter: MarkdownPainter?

    override func setFrameSize(_ size: NSSize) {
        let old = frame.width
        super.setFrameSize(size)
        guard size.width != old else { return }
        if painter?.page.tables.isEmpty == false { painter?.paintAll(self) }
        measure()
    }

    /// The page scrolls as a whole, so the text is as high as it needs.
    func measure() {
        guard let layoutManager, let textContainer, let editor else { return }
        layoutManager.ensureLayout(for: textContainer)
        tellSelection()
        let h = ceil(layoutManager.usedRect(for: textContainer).height) + textContainerInset.height * 2
        guard abs(h - editor.height) > 0.5 else { return }
        Task { [weak self] in
            editor.height = h
            // A new last line is in sight only once the page has made room for it.
            try? await Task.sleep(for: .milliseconds(30))
            if let self, self.window?.firstResponder === self { self.scrollRangeToVisible(self.selectedRange()) }
        }
    }

    /// As on a typewriter the line in hand stays where it is and the paper moves.
    func keepInMiddle() {
        guard NoteFocus.now != .off, window?.firstResponder === self, let layoutManager, let scroll = enclosingScrollView, let page = scroll.documentView else { return }
        let text = string as NSString, at = selectedRange().location
        let isNew = at == text.length && (at == 0 || text.character(at: at - 1) == 10)
        var line = isNew ? layoutManager.extraLineFragmentRect : layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: min(at, text.length - 1)), effectiveRange: nil)
        line = convert(line.offsetBy(dx: 0, dy: textContainerOrigin.y), to: page)
        let clip = scroll.contentView, most = max(0, page.frame.height - clip.bounds.height)
        // Near the top of the page there is nothing to move yet.
        let y = min(most, max(0, line.midY - clip.bounds.height * 0.45))
        guard abs(y - clip.bounds.minY) > 6, line.midY > clip.bounds.height * 0.45 else { return }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
        }
        scroll.reflectScrolledClipView(clip)
    }

    private func tellSelection() {
        guard let editor else { return }
        let r = selectedRange(), isChosen = !isDragging && window?.firstResponder === self && r.length > 0 && !(string as NSString).substring(with: r).contains("\n")
        let new = isChosen ? place(of: r) : nil
        // Not while the page is being laid out.
        if editor.selection != new { Task { editor.selection = new } }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        if selectedRange().length > 0 {
            let item = NSMenuItem(title: loc("Связать…"), action: #selector(askLink), keyEquivalent: "")
            item.target = self
            menu?.insertItem(item, at: 0)
            menu?.insertItem(.separator(), at: 1)
        }
        return menu
    }

    @objc private func askLink() { editor?.link() }

    func place(of r: NSRange) -> CGRect {
        guard let layoutManager, let textContainer else { return .zero }
        let g = layoutManager.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
        return layoutManager.boundingRect(forGlyphRange: g, in: textContainer).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    private func look() { painter?.look(self); measure() }

    override func becomeFirstResponder() -> Bool {
        let done = super.becomeFirstResponder()
        // The window tells who is first only afterwards.
        Task { look() }
        return done
    }

    override func resignFirstResponder() -> Bool {
        let done = super.resignFirstResponder()
        Task { look() }
        return done
    }

    private(set) var isDragging = false

    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 1, let i = character(at: e) {
            let keys = e.modifierFlags.intersection([.command, .shift, .option, .control])
            let isShown = painter?.page.active.map { NSLocationInRange(i, $0) } == true
            if keys == .command || keys.isEmpty && painter != nil && !isShown, let l = MarkdownSyntax.link(in: string, at: i) { editor?.opens?(l); return }
            if keys.isEmpty, let editor, let done = editor.now?.ticked(at: i) { editor.apply(done); return }
        }
        // Until the button is let go: lines that change their height would run from under the pointer.
        isDragging = true
        super.mouseDown(with: e)
        isDragging = false
        look()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        each(.noteBox) { r, _ in addCursorRect(place(of: r), cursor: .pointingHand) }
    }

    // MARK: What stands for the marks

    private func each(_ key: NSAttributedString.Key, in range: NSRange? = nil, _ body: (NSRange, Any) -> Void) {
        guard let textStorage else { return }
        textStorage.enumerateAttribute(key, in: range ?? NSRange(location: 0, length: textStorage.length)) { v, r, _ in if let v { body(r, v) } }
    }

    /// Where the letters stand, from the top of the view.
    private func baseline(_ i: Int) -> CGFloat {
        guard let layoutManager else { return 0 }
        let g = layoutManager.glyphIndexForCharacter(at: i)
        return layoutManager.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minY + layoutManager.location(forGlyphAt: g).y + textContainerOrigin.y
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let painter, let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return }
        let o = textContainerOrigin, left = o.x + MarkdownStyle.gutter, width = textContainer.size.width - MarkdownStyle.gutter
        let glyphs = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: textContainer)
        let seen = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        func lines(_ r: NSRange) -> CGRect {
            var out = CGRect.null
            layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(forCharacterRange: r, actualCharacterRange: nil)) { f, _, _, _, _ in out = out.union(f) }
            return out.offsetBy(dx: o.x, dy: o.y)
        }

        for b in painter.page.blocks where b.style == .codeBlock && NSIntersectionRange(b.range, seen).length > 0 {
            let r = lines(b.range)
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            NSBezierPath(roundedRect: CGRect(x: left, y: r.minY - 5, width: width, height: r.height + 5), xRadius: 10, yRadius: 10).fill()
        }
        each(.noteRow, in: seen) { r, _ in
            let r = lines(r)
            NSColor.separatorColor.setFill()
            CGRect(x: left, y: r.maxY - 1, width: width, height: 1).fill()
        }
        each(.noteBox, in: seen) { r, done in
            let p = place(of: r), y = baseline(r.location), isDone = done as? Bool == true
            let look = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular).applying(.init(paletteColors: isDone ? [.textBackgroundColor, .secondaryLabelColor] : [.secondaryLabelColor]))
            guard let i = NSImage(systemSymbolName: isDone ? "checkmark.square.fill" : "square", accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return }
            i.draw(in: CGRect(x: p.minX, y: y - 5.5 - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        each(.notePicture, in: seen) { r, name in
            guard let id = (name as? String).flatMap(UUID.init(uuidString:)) else { return }
            let l = lines(r), size = painter.shownSize(id)
            let place = CGRect(x: left, y: l.maxY - size.height - 7, width: size.width, height: size.height), shape = NSBezierPath(roundedRect: place, xRadius: 10, yRadius: 10)
            guard let i = painter.pictures[id] else {
                NSColor.labelColor.withAlphaComponent(0.06).setFill()
                shape.fill()
                return
            }
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            i.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
        }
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
    func makeNSView(context: Context) -> NSTextView {
        let v = MarkdownTextView(usingTextLayoutManager: false)
        v.editor = editor
        editor.source = source
        v.painter = context.coordinator.painter
        v.painter?.source = { [weak editor] in editor?.source?($0) ?? .init(id: $0, url: URL(filePath: "/dev/null"), key: nil) }
        v.textStorage?.delegate = context.coordinator.painter
        v.takesPicture = { [weak editor] in editor?.takesPicture?($0) }
        v.string = text
        v.delegate = context.coordinator
        v.isRichText = false
        v.allowsUndo = true
        v.usesFindBar = true
        v.drawsBackground = false
        v.textStorage?.setAttributes(MarkdownStyle.base, range: NSRange(location: 0, length: (v.string as NSString).length))
        v.typingAttributes = MarkdownStyle.base
        v.defaultParagraphStyle = MarkdownStyle.base[.paragraphStyle] as? NSParagraphStyle
        v.insertionPointColor = MarkdownStyle.cursor
        v.textContainer?.lineFragmentPadding = 0
        v.isVerticallyResizable = false
        v.isHorizontallyResizable = false
        v.textContainerInset = NSSize(width: 0, height: 4)
        v.textContainer?.widthTracksTextView = true
        v.textContainer?.size.height = CGFloat.greatestFiniteMagnitude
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
        if let p = context.coordinator.painter { p.paint(v) }
        editor.view = v
        editor.repaint = { [weak c = context.coordinator, weak v] in if let v { c?.painter?.focus(v, again: true) } }
        placeCursor(v)
        for n in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.undone), name: n, object: nil)
        }
        return v
    }

    func updateNSView(_ v: NSTextView, context: Context) {
        context.coordinator.parent = self
        // What is stored differs only where it was changed on another device.
        guard !editor.isApplying, !v.hasMarkedText(), let now = current(), v.string != now else { return }
        if v.window?.firstResponder === v { editor.apply(.following(NoteEditor.state(v), now)); return }
        v.string = now
        context.coordinator.painter?.paint(v)
        (v as? MarkdownTextView)?.measure()
    }
}

extension MarkdownEditor.Coordinator: NSTextViewDelegate {
    func textDidChange(_ n: Notification) {
        guard let v = n.object as? NSTextView else { return }
        painter?.paint(v)
        if !parent.editor.isApplying { changed(v) }
    }

    func textView(_ v: NSTextView, doCommandBy s: Selector) -> Bool {
        if !v.hasMarkedText(), parent.editor.takes(s) { return true }
        let back = s == #selector(NSResponder.insertBacktab(_:))
        guard !v.hasMarkedText(), back || s == #selector(NSResponder.insertTab(_:)), let e = parent.editor.now?.indented(outward: back) else { return false }
        parent.editor.apply(e)
        return true
    }

    func textViewDidChangeSelection(_ n: Notification) {
        guard let v = n.object as? MarkdownTextView else { return }
        look(v)
        if !v.isDragging, !parent.editor.isApplying { painter?.look(v); v.measure() }
    }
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
