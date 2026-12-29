import AppKit
import SwiftUI

extension NoteEditor {
    static func state(_ v: NSTextView) -> NoteEdit { NoteEdit(v.string, v.selectedRange()) }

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

    func replace(_ r: NSRange, _ s: String, in v: NSTextView) { v.insertText(s, replacementRange: r) }
    /// `insertText` has told the delegate, but before the cursor was put where it belongs.
    func changed(_ v: NSTextView) { (v.delegate as? MarkdownEditor.Coordinator)?.changed(v) }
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
