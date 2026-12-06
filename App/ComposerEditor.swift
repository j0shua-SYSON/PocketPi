import SwiftUI
import UIKit

private final class DraftSelection {
    var range:NSRange?
}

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
    @State private var fullEditorFocused = false
    @State private var selection = DraftSelection()
    @State private var handoff = 0
    @ScaledMetric(relativeTo:.body) private var previewHeight:CGFloat = 60

    var body:some View {
        ComposerEditor(text:$text,focused:inlineFocus,prompt:prompt,selection:selection,handoff:handoff) { exceedsLimit in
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
                }.buttonStyle(.plain).accessibilityLabel("Edit full message").accessibilityValue(String(text.prefix(180)))
            }
        }
        .onChange(of:focused) {
            if focused && longDraft && !expanded { openEditor() }
        }
        .sheet(isPresented:$expanded,onDismiss:{ handoff &+= 1 }) {
            NavigationStack {
                ComposerEditor(text:$text,focused:$fullEditorFocused,prompt:"Full message",selection:selection,fullPage:true)
                    .frame(maxWidth:.infinity,maxHeight:.infinity).padding(.horizontal,16)
                    .navigationTitle("Edit message").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { expanded = false } } }
                    .onAppear { fullEditorFocused = true }.onDisappear { fullEditorFocused = false }
            }.presentationDetents([.large])
        }
    }
    private var inlineFocus:Binding<Bool> {
        Binding(get:{ focused && !longDraft && !expanded },set:{ value in
            if !longDraft && !expanded { focused = value }
        })
    }
    private func openEditor() { focused = false; expanded = true }
}

private struct ComposerEditor:UIViewRepresentable {
    @Binding var text:String
    @Binding var focused:Bool
    let prompt:String
    let selection:DraftSelection
    var fullPage = false
    var handoff = 0
    var overflow:(Bool) -> Void = { _ in }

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
        var appliedHandoff = 0
        var maxInlineHeight:CGFloat = 0
        init(_ editor:ComposerEditor) { self.editor = editor }
        func measureInlineLimit(like view:UITextView) {
            let measure = UITextView()
            measure.font = view.font
            measure.textContainerInset = view.textContainerInset
            measure.textContainer.lineFragmentPadding = view.textContainer.lineFragmentPadding
            measure.isScrollEnabled = false
            measure.text = Array(repeating:"M",count:6).joined(separator:"\n")
            maxInlineHeight = ceil(measure.sizeThatFits(CGSize(width:1024,height:CGFloat.greatestFiniteMagnitude)).height)
        }
        func textViewDidChange(_ textView:UITextView) {
            (textView as? TextView)?.placeholder.isHidden = !textView.text.isEmpty
            editor.text = textView.text
            textView.invalidateIntrinsicContentSize()
        }
        func textViewDidChangeSelection(_ textView:UITextView) {
            if textView.isFirstResponder && textView.markedTextRange == nil {
                editor.selection.range = textView.selectedRange
                if !editor.fullPage { textView.invalidateIntrinsicContentSize() }
            }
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
        view.isScrollEnabled = fullPage
        view.bounces = fullPage
        view.showsVerticalScrollIndicator = fullPage
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        view.accessibilityIdentifier = fullPage ? "full-message-editor" : "composer"
        view.text = text
        if fullPage, let range = selection.range, NSMaxRange(range) <= (text as NSString).length {
            view.selectedRange = range
        }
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
        if view.font != font || (!fullPage && context.coordinator.maxInlineHeight == 0) {
            view.font = font
            view.placeholder.font = font
            if !fullPage { context.coordinator.measureInlineLimit(like:view) }
        }
        view.autocapitalizationType = .sentences
        view.accessibilityLabel = prompt
        view.placeholder.text = prompt
        if view.text != text && view.markedTextRange == nil { view.text = text }
        if handoff != context.coordinator.appliedHandoff && view.markedTextRange == nil {
            context.coordinator.appliedHandoff = handoff
            if let range = selection.range, NSMaxRange(range) <= (text as NSString).length { view.selectedRange = range }
        }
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
        guard !fullPage, let width = proposal.width, width > 0 else { return nil }
        let row = ceil(uiView.font?.lineHeight ?? 24)
        let inset = uiView.textContainerInset.top + uiView.textContainerInset.bottom
        let wanted = uiView.sizeThatFits(CGSize(width:width,height:.greatestFiniteMagnitude)).height
        let limit = max(context.coordinator.maxInlineHeight,row+inset)
        let exceeds = ceil(wanted) > limit+1
        let coordinator = context.coordinator
        if uiView.markedTextRange == nil && exceeds != coordinator.overflowed {
            coordinator.overflowed = exceeds
            DispatchQueue.main.async { if coordinator.overflowed == exceeds { coordinator.editor.overflow(exceeds) } }
        }
        return CGSize(width:width,height:min(limit,max(row+inset,ceil(wanted))))
    }
}
