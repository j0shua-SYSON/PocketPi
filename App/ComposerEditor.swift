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

struct ChatDraftField:View {
    @Binding var text:String
    @Binding var focused:Bool
    let prompt:String
    @State private var longDraft = false
    @State private var expanded = false
    @FocusState private var fullEditorFocused:Bool
    @ScaledMetric(relativeTo:.body) private var previewHeight:CGFloat = 60

    var body:some View {
        ComposerEditor(text:$text,focused:$focused,prompt:prompt) { exceedsLimit in
            longDraft = exceedsLimit
            if exceedsLimit && focused { openEditor() }
        }
        .opacity(longDraft ? 0 : 1)
        .accessibilityHidden(longDraft)
        .allowsHitTesting(!longDraft)
        .frame(maxHeight:longDraft ? previewHeight : nil)
        .overlay(alignment:.leading) {
            if longDraft {
                Button(action:openEditor) {
                    HStack(alignment:.center) {
                        Text(verbatim:text).font(.title3).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName:"arrow.up.left.and.arrow.down.right").foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Edit full message")
            }
        }
        .sheet(isPresented:$expanded) {
            NavigationStack {
                TextEditor(text:$text).font(.title3).padding(.horizontal,12)
                    .accessibilityLabel("Full message").focused($fullEditorFocused)
                    .navigationTitle("Edit message").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { expanded = false } } }
                    .onAppear { fullEditorFocused = true }
            }.presentationDetents([.large])
        }
    }
    private func openEditor() { focused = false; expanded = true }
}

private struct ComposerEditor:UIViewRepresentable {
    @Binding var text:String
    @Binding var focused:Bool
    let prompt:String
    let overflow:(Bool) -> Void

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
        var overflowed = false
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
        view.isScrollEnabled = false
        view.bounces = false
        view.showsVerticalScrollIndicator = false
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
        let font = UIFont.preferredFont(forTextStyle:.title3,compatibleWith:view.traitCollection)
        if view.font != font { view.font = font; view.placeholder.font = font }
        view.autocapitalizationType = .sentences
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
        let limit = row*6+inset
        let exceeds = ceil(wanted) > limit+1
        let coordinator = context.coordinator
        if exceeds != coordinator.overflowed {
            coordinator.overflowed = exceeds
            DispatchQueue.main.async { if coordinator.overflowed == exceeds { coordinator.editor.overflow(exceeds) } }
        }
        return CGSize(width:width,height:min(limit,max(row+inset,ceil(wanted))))
    }
}
