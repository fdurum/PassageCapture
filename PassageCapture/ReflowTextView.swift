import SwiftUI
import AppKit

/// An editable NSTextView showing the reflowed page. Uncertain spots are marked:
///  • orange background — a line Vision wasn't confident about
///  • purple dotted underline — a line-end hyphen was removed (check words like "Cross-roads")
/// You can fix recognition mistakes directly in the text before saving a highlight.
struct ReflowTextView: NSViewRepresentable {
    var result: ReflowResult
    var version: Int
    /// A selection to make from outside (a swipe on the photo), applied whenever its version changes.
    var selectionRequest: NSRange? = nil
    var selectionRequestVersion = 0
    var onSelectionChange: (NSRange, String) -> Void
    var onEdit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isEditable = true
        textView.isRichText = true
        textView.usesFontPanel = false
        textView.allowsUndo = true
        textView.textContainerInset = NSSize(width: 14, height: 14)
        textView.typingAttributes = Self.baseAttributes
        textView.delegate = context.coordinator
        context.coordinator.textView = textView
        context.coordinator.apply(result)
        context.coordinator.appliedVersion = version
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.appliedVersion != version {
            context.coordinator.appliedVersion = version
            context.coordinator.apply(result)
        }
        if context.coordinator.appliedSelectionVersion != selectionRequestVersion {
            context.coordinator.appliedSelectionVersion = selectionRequestVersion
            if let range = selectionRequest { context.coordinator.select(range) }
        }
    }

    static var baseAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 10
        return [
            .font: NSFont.systemFont(ofSize: 15),
            .foregroundColor: NSColor.textColor,
            .paragraphStyle: paragraph
        ]
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ReflowTextView
        weak var textView: NSTextView?
        var appliedVersion = -1
        var appliedSelectionVersion = 0
        private var isApplying = false

        init(parent: ReflowTextView) { self.parent = parent }

        func apply(_ result: ReflowResult) {
            guard let textView, let storage = textView.textStorage else { return }
            isApplying = true
            defer { isApplying = false }

            let attributed = NSMutableAttributedString(string: result.text, attributes: ReflowTextView.baseAttributes)
            let length = attributed.length
            func valid(_ r: NSRange) -> Bool { r.location != NSNotFound && NSMaxRange(r) <= length && r.length > 0 }

            for r in result.lowConfidenceRanges where valid(r) {
                attributed.addAttributes([
                    .backgroundColor: NSColor.systemOrange.withAlphaComponent(0.25),
                    .toolTip: "Low recognition confidence — check against the photo"
                ], range: r)
            }
            for r in result.hyphenJoinRanges where valid(r) {
                attributed.addAttributes([
                    .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                    .underlineColor: NSColor.systemPurple,
                    .toolTip: "A line-end hyphen was removed here — put it back if the word is really hyphenated"
                ], range: r)
            }
            storage.setAttributedString(attributed)
            textView.setSelectedRange(NSRange(location: 0, length: 0))
        }

        /// Selects a range chosen on the photo and scrolls it into view. Reports it like a selection made
        /// by hand, so the photo highlights and the Save button follow.
        func select(_ range: NSRange) {
            guard let textView, NSMaxRange(range) <= (textView.string as NSString).length else { return }
            if textView.window?.firstResponder !== textView { textView.window?.makeFirstResponder(textView) }
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplying, let textView else { return }
            let range = textView.selectedRange()
            let text = (textView.string as NSString).substring(with: range)
            parent.onSelectionChange(range, text)
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplying else { return }
            parent.onEdit()
        }
    }
}
