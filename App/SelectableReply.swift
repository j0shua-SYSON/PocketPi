import SwiftUI
import UIKit

struct SelectableReply:UIViewRepresentable {
    let paragraphs:[AssistantText.Block]
    var literal:String?
    var onSelection:() -> Void = {}

    final class Coordinator:NSObject,UITextViewDelegate {
        var paragraphs:[AssistantText.Block]?
        var literal:String?
        var category:UIContentSizeCategory?
        var onSelection:() -> Void = {}
        func textViewDidChangeSelection(_ textView:UITextView) {
            if textView.isFirstResponder && textView.selectedRange.length > 0 { onSelection() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context:Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.contentInsetAdjustmentBehavior = .never
        view.adjustsFontForContentSizeCategory = true
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        return view
    }
    func updateUIView(_ view:UITextView,context:Context) {
        let coordinator = context.coordinator
        coordinator.onSelection = onSelection
        let category = view.traitCollection.preferredContentSizeCategory
        guard coordinator.paragraphs != paragraphs || coordinator.literal != literal || coordinator.category != category else { return }
        coordinator.paragraphs = paragraphs
        coordinator.literal = literal
        coordinator.category = category
        view.accessibilityIdentifier = literal == nil ? "assistant-output" : "output-text"
        view.isScrollEnabled = literal != nil
        let content:NSAttributedString
        if let literal {
            let font = UIFontMetrics(forTextStyle:.callout).scaledFont(for:.monospacedSystemFont(ofSize:16,weight:.regular),compatibleWith:view.traitCollection)
            content = NSAttributedString(string:literal,attributes:[.font:font,.foregroundColor:UIColor.label])
        } else { content = formatted(traits:view.traitCollection) }
        let selection = view.selectedRange
        let oldLength = view.textStorage.length
        if view.isFirstResponder, selection.length > 0, oldLength <= content.length,
           content.attributedSubstring(from:NSRange(location:0,length:oldLength)).isEqual(to:view.textStorage) {
            view.textStorage.append(content.attributedSubstring(from:NSRange(location:oldLength,length:content.length-oldLength)))
        } else {
            view.textStorage.setAttributedString(content)
            if selection.length > 0 && NSMaxRange(selection) <= content.length { view.selectedRange = selection }
        }
        view.invalidateIntrinsicContentSize()
    }
    func sizeThatFits(_ proposal:ProposedViewSize,uiView:UITextView,context:Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        if literal != nil, let height = proposal.height { return CGSize(width:width,height:height) }
        let height = uiView.sizeThatFits(CGSize(width:width,height:CGFloat.greatestFiniteMagnitude)).height
        return CGSize(width:width,height:ceil(height))
    }
    private func formatted(traits:UITraitCollection) -> NSAttributedString {
        let result = NSMutableAttributedString(string:"")
        for (index,block) in paragraphs.enumerated() {
            let base = UIFont.preferredFont(forTextStyle:block.style == .heading ? .headline : .body,compatibleWith:traits)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            paragraph.paragraphSpacing = 9
            let inline = (try? AttributedString(markdown:block.text,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(block.text)
            for run in inline.runs {
                let intent = run.inlinePresentationIntent ?? []
                var font = intent.contains(.code) ? UIFont.monospacedSystemFont(ofSize:base.pointSize,weight:.regular) : base
                var styles = font.fontDescriptor.symbolicTraits
                if intent.contains(.stronglyEmphasized) { styles.insert(.traitBold) }
                if intent.contains(.emphasized) { styles.insert(.traitItalic) }
                if let descriptor = font.fontDescriptor.withSymbolicTraits(styles) { font = UIFont(descriptor:descriptor,size:font.pointSize) }
                var attributes:[NSAttributedString.Key:Any] = [.font:font,.foregroundColor:UIColor.label,.paragraphStyle:paragraph]
                if let url = run.link { attributes[.link] = url }
                if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                result.append(NSAttributedString(string:String(inline[run.range].characters),attributes:attributes))
            }
            if index < paragraphs.count-1 { result.append(NSAttributedString(string:"\n",attributes:[.font:base,.paragraphStyle:paragraph])) }
        }
        return result
    }
}
