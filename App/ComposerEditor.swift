import SwiftUI
import UIKit

extension View {
    func dismissKeyboardOnDownwardSwipe(while editing:Bool,perform dismiss:@escaping () -> Void) -> some View {
        simultaneousGesture(DragGesture(minimumDistance:12,coordinateSpace:.global).onEnded { drag in
            let down = drag.translation.height
            if editing && down > 40 && down > abs(drag.translation.width)*1.35 && drag.predictedEndTranslation.height >= down-5 { dismiss() }
        },including:editing ? .all : .subviews)
    }
}

struct ComposerEditor:UIViewRepresentable {
    @Binding var text:String
    @Binding var focused:Bool
    let prompt:String
    let shell:Bool

    final class TextView:UITextView {
        let placeholder = UILabel()
        override func layoutSubviews() {
            super.layoutSubviews()
            let inset = textContainerInset
            let padding = textContainer.lineFragmentPadding
            let width = max(0,bounds.width-inset.left-inset.right-2*padding)
            placeholder.frame = CGRect(x:inset.left+padding,y:inset.top,width:width,height:ceil(font?.lineHeight ?? 24))
        }
    }
    final class Coordinator:NSObject,UITextViewDelegate {
        var editor:ComposerEditor
        init(_ editor:ComposerEditor) { self.editor = editor }
        func textViewDidChange(_ textView:UITextView) {
            (textView as? TextView)?.placeholder.isHidden = !textView.text.isEmpty
            editor.text = textView.text
            textView.invalidateIntrinsicContentSize()
        }
        func textViewDidBeginEditing(_ textView:UITextView) { if !editor.focused { editor.focused = true } }
        func textViewDidEndEditing(_ textView:UITextView) { if editor.focused { editor.focused = false } }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context:Context) -> TextView {
        let view = TextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textColor = .label
        view.textContainerInset = UIEdgeInsets(top:4,left:0,bottom:4,right:0)
        view.textContainer.lineFragmentPadding = 0
        view.contentInsetAdjustmentBehavior = .never
        view.keyboardDismissMode = .interactive
        view.alwaysBounceVertical = true
        view.showsVerticalScrollIndicator = true
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        view.accessibilityIdentifier = "composer"
        view.placeholder.isUserInteractionEnabled = false
        view.placeholder.isAccessibilityElement = false
        view.placeholder.adjustsFontForContentSizeCategory = true
        view.placeholder.textColor = .placeholderText
        view.addSubview(view.placeholder)
        return view
    }
    func updateUIView(_ view:TextView,context:Context) {
        context.coordinator.editor = self
        let font = shell ? UIFontMetrics(forTextStyle:.body).scaledFont(for:UIFont.monospacedSystemFont(ofSize:17,weight:.regular),compatibleWith:view.traitCollection) : UIFont.preferredFont(forTextStyle:.title3,compatibleWith:view.traitCollection)
        if view.font != font { view.font = font; view.placeholder.font = font }
        view.autocapitalizationType = shell ? .none : .sentences
        view.autocorrectionType = shell ? .no : .default
        view.smartDashesType = shell ? .no : .default
        view.smartQuotesType = shell ? .no : .default
        view.spellCheckingType = shell ? .no : .default
        view.accessibilityLabel = prompt
        view.placeholder.text = prompt
        if view.text != text && view.markedTextRange == nil { view.text = text }
        view.placeholder.isHidden = !view.text.isEmpty
        if !focused && view.isFirstResponder { view.resignFirstResponder() }
        if focused && !view.isFirstResponder {
            let coordinator = context.coordinator
            DispatchQueue.main.async { [weak view] in
                guard let view, view.window != nil, coordinator.editor.focused else { return }
                view.becomeFirstResponder()
            }
        }
    }
    func sizeThatFits(_ proposal:ProposedViewSize,uiView:TextView,context:Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let row = ceil(uiView.font?.lineHeight ?? 24)
        let inset = uiView.textContainerInset.top + uiView.textContainerInset.bottom
        let wanted = uiView.sizeThatFits(CGSize(width:width,height:.greatestFiniteMagnitude)).height
        return CGSize(width:width,height:min(row*7+inset,max(row+inset,ceil(wanted))))
    }
}
