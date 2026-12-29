import SwiftUI
import UIKit

extension NoteEditor {
    static func state(_ v: UITextView) -> NoteEdit { NoteEdit(v.text, v.selectedRange) }

    func focus() { view?.becomeFirstResponder() }
    func hide() { view?.endEditing(true) }

    func replace(_ r: NSRange, _ s: String, in v: UITextView) {
        if let from = v.position(from: v.beginningOfDocument, offset: r.location), let to = v.position(from: from, offset: r.length), let t = v.textRange(from: from, to: to) { v.replace(t, withText: s) }
    }

    func changed(_ v: UITextView) { v.delegate?.textViewDidChange?(v) }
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
