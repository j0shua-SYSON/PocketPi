import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension View {
    /// Any drag of a scroll view puts the keyboard away. `scrollDismissesKeyboard` covers SwiftUI fields;
    /// this also covers the UIKit composer, whose focus lives in a SwiftUI binding.
    @ViewBuilder func dismissesKeyboardOnDrag(_ dismiss:@escaping () -> Void) -> some View {
        if #available(iOS 18.0, *) {
            onScrollPhaseChange { _,phase in if phase == .interacting { dismiss() } }
        } else { self }
    }
    func dismissKeyboardOnDownwardSwipe(while editing:Bool,perform dismiss:@escaping () -> Void) -> some View {
        simultaneousGesture(DragGesture(minimumDistance:12,coordinateSpace:.global).onEnded { drag in
            let down = drag.translation.height
            if editing && down > 40 && down > abs(drag.translation.width)*1.35 && drag.predictedEndTranslation.height >= down-5 { dismiss() }
        },including:editing ? .all : .subviews)
    }
}

// A single native text view keeps selection, undo history and marked text while growing.
@MainActor final class ComposerFocus {
    weak var view:UITextView?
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

    final class Coordinator:NSObject,UITextViewDelegate,UIGestureRecognizerDelegate {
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
        /// A downward swipe on the draft puts the keyboard away, like the transcript above it.
        @objc func swipe(_ pan:UIPanGestureRecognizer) {
            guard pan.state == .changed || pan.state == .ended, let view = pan.view as? UITextView, view.isFirstResponder else { return }
            let travel = pan.translation(in:view), speed = pan.velocity(in:view)
            let atTop = !view.isScrollEnabled || view.contentOffset.y <= -view.adjustedContentInset.top + 1
            if atTop && travel.y > 28 && travel.y > abs(travel.x) * 1.4 && speed.y > -20 {
                pan.isEnabled = false; pan.isEnabled = true
                view.resignFirstResponder()
            }
        }
        /// Only a mostly downward drag starts the swipe; sideways drags belong to the chat list drawer and to scrollers.
        func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            var motion = pan.velocity(in:pan.view)
            // A slow drag can begin with no measured speed; its direction so far decides instead.
            if motion == .zero { motion = pan.translation(in:pan.view) }
            return motion.y > abs(motion.x)
        }
        /// Only alongside the text view's own scrolling: running with the loupe or selection handles would put the
        /// keyboard away mid-selection whenever a drag went downward.
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool {
            other === (gestureRecognizer.view as? UIScrollView)?.panGestureRecognizer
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
        // Scrolling a long draft must not pull the keyboard away; the swipe recognizer handles dismissal at the top.
        view.keyboardDismissMode = .none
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
        view.placeholder.textColor = .placeholderText
        view.placeholder.textAlignment = .natural
        view.addSubview(view.placeholder)
        view.text = text
        let swipe = UIPanGestureRecognizer(target:context.coordinator,action:#selector(Coordinator.swipe(_:)))
        swipe.cancelsTouchesInView = false
        swipe.delaysTouchesBegan = false
        swipe.delegate = context.coordinator
        view.addGestureRecognizer(swipe)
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
