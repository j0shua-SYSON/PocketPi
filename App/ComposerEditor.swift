import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A native pan surface for controls and short drafts. The keyboard follows the
/// finger, while the bar itself stays pinned when the scroll view rubber-bands.
struct KeyboardDragSurface<Surface:View>: View {
    var enabled:Bool
    var tracking:Binding<Bool> = .constant(false)
    @ViewBuilder var content:() -> Surface
    @State private var height:CGFloat?

    var body:some View {
        ScrollView(.vertical) {
            content()
                .frame(maxWidth:.infinity)
                .onGeometryChange(for:CGFloat.self) { ceil($0.size.height) } action: { height = $0 }
                .visualEffect { content,geometry in
                    content.offset(y: -geometry.frame(in:.scrollView(axis:.vertical)).minY)
                }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(enabled ? .always : .basedOnSize,axes:.vertical)
        .scrollDismissesKeyboard(enabled ? .interactively : .never)
        .scrollClipDisabled()
        .frame(height:height ?? 60)
        .modifier(DragTracking(tracking:tracking))
    }

    private struct DragTracking:ViewModifier {
        @Binding var tracking:Bool
        @ViewBuilder func body(content:Content) -> some View {
            if #available(iOS 18,*) {
                content.onScrollPhaseChange { _,phase in
                    tracking = phase == .tracking || phase == .interacting || phase == .decelerating
                }.onDisappear { tracking = false }
            } else { content }
        }
    }
}

// A single native text view keeps selection, undo history and marked text while growing.
@MainActor final class ComposerFocus {
    weak var view:UITextView?
    var dragging = false
    func insert(_ text: String, fallback: Binding<String>, prefix: Bool = false, replacing range: NSRange? = nil) {
        guard let view, let start = view.position(from: view.beginningOfDocument, offset: range?.location ?? (prefix ? 0 : view.selectedRange.location)),
              let end = view.position(from: start, offset: range?.length ?? (prefix ? 0 : view.selectedRange.length)),
              let selection = view.textRange(from: start, to: end) else {
            fallback.wrappedValue = prefix ? text + fallback.wrappedValue : fallback.wrappedValue + text
            return
        }
        view.replace(selection, withText: text)
        fallback.wrappedValue = view.text
    }

    func insertLink(_ url:URL,fallback:Binding<String>) {
        let text = view?.text ?? fallback.wrappedValue
        let location = min(view?.selectedRange.location ?? text.utf16.count,text.utf16.count)
        let preceding = (text as NSString).substring(to:location).last
        let separator = preceding.map { !$0.isWhitespace } == true ? " " : ""
        insert(separator + url.absoluteString,fallback:fallback)
    }

    func committedText(fallback:String) -> String {
        guard let view else { return fallback }
        view.unmarkText()
        return view.text
    }
}

struct ChatDraftField:UIViewRepresentable {
    @Binding var text:String
    @Binding var focused:Bool
    /// The draft being edited. One text view serves every draft so switching chats never drops the keyboard.
    var identity:UUID? = nil
    let prompt:String
    let input:ComposerFocus
    let canSend:Bool
    let maximumHeight:CGFloat
    var receive: (([NSItemProvider]) -> Void)? = nil
    var complete: (() -> Bool)? = nil
    var selectionChanged: ((NSRange) -> Void)? = nil
    let submit:() -> Void

    final class TextView:UITextView {
        let placeholder = UILabel()
        var receive: (([NSItemProvider]) -> Void)?
        var complete: (() -> Bool)?
        override func accessibilityPerformEscape() -> Bool { resignFirstResponder() }
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), receive != nil,
               UIPasteboard.general.contains(pasteboardTypes: [UTType.image.identifier, UTType.fileURL.identifier]) { return true }
            return super.canPerformAction(action, withSender: sender)
        }
        override func paste(_ sender: Any?) {
            let providers = UIPasteboard.general.itemProviders.filter(Self.supported)
            if !providers.isEmpty, let receive { receive(providers) } else { super.paste(sender) }
        }
        override func paste(itemProviders: [NSItemProvider]) {
            let attachments = itemProviders.filter(Self.supported)
            if !attachments.isEmpty, let receive { receive(attachments) } else { super.paste(itemProviders: itemProviders) }
        }
        private static func supported(_ provider: NSItemProvider) -> Bool {
            // Rich text from Pages, Mail or Numbers carries a rendered image too; paste that as text.
            let text = [UTType.plainText,.rtf,.html].contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
            return !text && (provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) || provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        }
        var sendFromKeyboard:(() -> Bool)?
        override func layoutSubviews() {
            super.layoutSubviews()
            let inset = textContainerInset
            let padding = textContainer.lineFragmentPadding
            let width = max(0,bounds.width-inset.left-inset.right-2*padding)
            let height = ceil(placeholder.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            placeholder.frame = CGRect(x:inset.left+padding,y:inset.top,width:width,height:height)
        }
        override func pressesBegan(_ presses:Set<UIPress>,with event:UIPressesEvent?) {
            if presses.count == 1, let key = presses.first?.key, key.modifierFlags.intersection([.shift,.alternate,.command,.control]).isEmpty,
               [.keyboardTab, .keyboardReturnOrEnter].contains(key.keyCode), markedTextRange == nil, complete?() == true { return }
            if presses.count == 1, let key = presses.first?.key,
               key.keyCode == .keyboardReturnOrEnter, !key.modifierFlags.contains(.shift),
               !key.modifierFlags.contains(.alternate), !key.modifierFlags.contains(.control),
               markedTextRange == nil, sendFromKeyboard?() == true { return }
            super.pressesBegan(presses,with:event)
        }
    }

    final class Coordinator:NSObject,UITextViewDelegate {
        var editor:ChatDraftField
        var identity:UUID?
        /// The focus SwiftUI last asked for. Focus requests are edges, not levels: a request that cannot be
        /// honoured (a sheet is up) is dropped instead of being retried on every later redraw.
        var requestedFocus = false
        init(_ editor:ChatDraftField) { self.editor = editor; identity = editor.identity }
        func focus(_ view:TextView,attempt:Int = 0) {
            guard editor.focused, requestedFocus, !view.isFirstResponder else { return }
            if view.window != nil, view.becomeFirstResponder() { return }
            if attempt < 3 {
                DispatchQueue.main.asyncAfter(deadline:.now() + 0.15 * Double(attempt + 1)) { [weak self, weak view] in
                    if let self, let view { self.focus(view,attempt:attempt + 1) }
                }
            } else { requestedFocus = false; editor.focused = false }
        }
        // Let an overflowing draft scroll normally until the reader reaches the top.
        func scrollViewWillBeginDragging(_ scrollView:UIScrollView) {
            editor.input.dragging = true
            updateDismissal(scrollView)
        }
        func scrollViewDidScroll(_ scrollView:UIScrollView) {
            if scrollView.isDragging { updateDismissal(scrollView) }
        }
        private func updateDismissal(_ scrollView:UIScrollView) {
            let atTop = scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 1
            scrollView.keyboardDismissMode = atTop ? .interactive : .none
        }
        func scrollViewDidEndDragging(_ scrollView:UIScrollView,willDecelerate decelerate:Bool) {
            editor.input.dragging = false
        }
        func textViewDidChange(_ view:UITextView) {
            editor.text = view.text
            (view as? TextView)?.placeholder.isHidden = !view.text.isEmpty
            view.invalidateIntrinsicContentSize()
        }
        func textViewDidChangeSelection(_ view:UITextView) {
            let range = view.selectedRange
            DispatchQueue.main.async { [weak self] in self?.editor.selectionChanged?(range) }
        }
        func textViewDidBeginEditing(_ view:UITextView) { requestedFocus = true; if !editor.focused { editor.focused = true } }
        func textViewDidEndEditing(_ view:UITextView) { requestedFocus = false; if editor.focused { editor.focused = false } }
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
        view.alwaysBounceVertical = false
        view.keyboardDismissMode = .interactive
        view.adjustsFontForContentSizeCategory = true
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.autocapitalizationType = .none
        view.autocorrectionType = .default
        view.spellCheckingType = .default
        view.placeholder.numberOfLines = 0
        view.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        view.accessibilityIdentifier = "composer"
        view.placeholder.isUserInteractionEnabled = false
        view.placeholder.isAccessibilityElement = false
        view.placeholder.textColor = .label
        view.placeholder.textAlignment = .natural
        view.addSubview(view.placeholder)
        view.text = text
        input.view = view
        let coordinator = context.coordinator
        view.sendFromKeyboard = { [weak coordinator] in
            guard let editor = coordinator?.editor, editor.canSend else { return false }
            editor.submit()
            return true
        }
        return view
    }

    func updateUIView(_ view:TextView,context:Context) {
        context.coordinator.editor = self
        input.view = view
        let font = UIFont.preferredFont(forTextStyle:.body,compatibleWith:view.traitCollection)
        // Reassigning the font restyles the whole draft and interrupts marked (IME) text, so only do it when it changes.
        if view.font != font { view.font = font }
        if view.placeholder.font != font { view.placeholder.font = font }
        if view.placeholder.text != prompt { view.placeholder.text = prompt; view.setNeedsLayout() }
        view.accessibilityLabel = "Message"
        view.accessibilityHint = prompt
        view.placeholder.alpha = context.environment.colorSchemeContrast == .increased ? 0.9 : 0.72
        view.receive = receive
        view.complete = complete
        view.isEditable = context.environment.isEnabled
        view.alpha = view.isEditable ? 1 : 0.65
        if view.isEditable { view.accessibilityTraits.remove(.notEnabled) } else { view.accessibilityTraits.insert(.notEnabled) }
        if receive != nil, view.pasteConfiguration == nil {
            view.pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.text.identifier, UTType.image.identifier, UTType.fileURL.identifier])
        }
        if context.coordinator.identity != identity {
            // Another chat's draft: replace the text without tearing down the view or the keyboard.
            context.coordinator.identity = identity
            view.unmarkText()
            view.text = text
            view.undoManager?.removeAllActions()
            let end = (text as NSString).length
            view.selectedRange = NSRange(location:end,length:0)
            view.invalidateIntrinsicContentSize()
        } else if view.text != text && (text.isEmpty || view.markedTextRange == nil) {
            if text.isEmpty { view.unmarkText() }
            view.text = text
            view.invalidateIntrinsicContentSize()
        }
        view.placeholder.isHidden = !view.text.isEmpty
        let coordinator = context.coordinator
        if focused != coordinator.requestedFocus {
            coordinator.requestedFocus = focused
            if !focused && view.isFirstResponder { view.resignFirstResponder() }
            if focused && !view.isFirstResponder {
                DispatchQueue.main.async { [weak view] in if let view { coordinator.focus(view) } }
            }
        }
    }

    func sizeThatFits(_ proposal:ProposedViewSize,uiView:TextView,context:Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let row = ceil(uiView.font?.lineHeight ?? 22)
        let wanted = ceil(uiView.sizeThatFits(CGSize(width:width,height:.greatestFiniteMagnitude)).height)
        let placeholderHeight = text.isEmpty ? uiView.placeholder.sizeThatFits(CGSize(width:width,height:.greatestFiniteMagnitude)).height : 0
        let minimum = ceil(max(row, placeholderHeight)) + 8
        let limit = max(minimum,maximumHeight)
        let overflow = wanted > limit + 1
        if uiView.isScrollEnabled != overflow {
            uiView.isScrollEnabled = overflow
            // Keep the caret visible after crossing the height cap, and drop stale offsets below it.
            DispatchQueue.main.async { [weak uiView] in
                guard let uiView else { return }
                if overflow { uiView.scrollRangeToVisible(uiView.selectedRange) } else { uiView.contentOffset = .zero }
            }
        }
        return CGSize(width:width,height:min(limit,max(minimum,wanted)))
    }
}
