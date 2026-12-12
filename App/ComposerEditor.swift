import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The browser address row contains a single-line text field.
struct KeyboardDragSurface<Surface:View>: View {
    var enabled:Bool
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
    }
}

/// An empty hit surface behind the composer handles only the spaces between
/// controls. The editor has its own native pan and never sits inside this view.
struct ComposerKeyboardBackdrop:UIViewRepresentable {
    let input:ComposerFocus
    let focused:Bool

    final class Backdrop:UIScrollView,UIScrollViewDelegate {
        weak var input:ComposerFocus?
        private weak var owner:UIView?
        private var previous:CGFloat = 0
        private var applied:CGFloat?
        var active = false {
            didSet {
                guard oldValue != active else { return }
                isScrollEnabled = active
                if active { setNeedsLayout() } else { releaseGuide() }
            }
        }

        override init(frame:CGRect) {
            super.init(frame:frame)
            delegate = self
            backgroundColor = .clear
            contentInsetAdjustmentBehavior = .never
            keyboardDismissMode = .interactive
            showsVerticalScrollIndicator = false
            alwaysBounceVertical = true
            scrollsToTop = false
            isScrollEnabled = false
            delaysContentTouches = false
            accessibilityElementsHidden = true
            addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(focusField)))
        }
        required init?(coder:NSCoder) { return nil }

        @objc private func focusField() { _ = input?.view?.becomeFirstResponder() }
        func scrollViewWillBeginDragging(_ scrollView:UIScrollView) { input?.dragging = true }
        func scrollViewDidEndDragging(_ scrollView:UIScrollView,willDecelerate decelerate:Bool) {
            input?.dragging = false
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { releaseGuide() } else { setNeedsLayout() }
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard active, window != nil, bounds.height > 0 else { return }
            let padding = ceil(bounds.height)
            if let owner, owner.window === window, applied == padding { return }
            var node:UIResponder? = next
            while let current = node, !(current is UIViewController) { node = current.next }
            guard let host = (node as? UIViewController)?.viewIfLoaded else { return }
            let guide = host.keyboardLayoutGuide
            if owner !== host {
                releaseGuide()
                owner = host
                previous = guide.keyboardDismissPadding
            }
            applied = padding
            if guide.keyboardDismissPadding != padding { guide.keyboardDismissPadding = padding }
        }
        func releaseGuide() {
            if let guide = owner?.keyboardLayoutGuide, let applied, guide.keyboardDismissPadding == applied {
                guide.keyboardDismissPadding = previous
            }
            owner = nil
            applied = nil
        }
    }

    func makeUIView(context:Context) -> Backdrop { Backdrop(frame:.zero) }
    func updateUIView(_ view:Backdrop,context:Context) {
        view.input = input
        view.active = focused
    }
    static func dismantleUIView(_ view:Backdrop,coordinator:()) {
        view.releaseGuide()
        view.delegate = nil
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
        private var cachedFit:(width:CGFloat,font:UIFont?,empty:Bool,height:CGFloat)?
        func invalidateFit() {
            cachedFit = nil
            invalidateIntrinsicContentSize()
        }
        func fittedHeight(width:CGFloat) -> CGFloat {
            let empty = !hasText
            if let fit = cachedFit, fit.width == width, fit.font == font, fit.empty == empty { return fit.height }
            let size = CGSize(width:width,height:.greatestFiniteMagnitude)
            let line = ceil(font?.lineHeight ?? 22)
            let padding = textContainerInset.top + textContainerInset.bottom
            let height = empty ? ceil(max(line,placeholder.sizeThatFits(size).height) + padding)
                               : max(line + padding,ceil(sizeThatFits(size).height))
            cachedFit = (width,font,empty,height)
            return height
        }
        var fits:Bool { contentSize.height <= bounds.height + 1 }
        func updateScrolling() {
            let short = fits
            if showsVerticalScrollIndicator == short { showsVerticalScrollIndicator = !short }
            // A touch beginning further down a long draft scrolls that draft
            // until the finger lifts. Never switch recognizers mid-gesture.
            if !isTracking && !isDragging && !isDecelerating {
                let mode:UIScrollView.KeyboardDismissMode = short || contentOffset.y <= 1 ? .interactive : .none
                if keyboardDismissMode != mode { keyboardDismissMode = mode }
            }
            if short && bounds.height > 0 && contentOffset.y != 0 {
                contentOffset = .zero
            }
        }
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
            updateScrolling()
            guard !placeholder.isHidden else { return }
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
        func scrollViewWillBeginDragging(_ scrollView:UIScrollView) {
            editor.input.dragging = true
        }
        func scrollViewDidScroll(_ scrollView:UIScrollView) {
            (scrollView as? TextView)?.updateScrolling()
        }
        func scrollViewDidEndDragging(_ scrollView:UIScrollView,willDecelerate decelerate:Bool) {
            editor.input.dragging = false
            if !decelerate { (scrollView as? TextView)?.updateScrolling() }
        }
        func scrollViewDidEndDecelerating(_ scrollView:UIScrollView) {
            (scrollView as? TextView)?.updateScrolling()
        }
        func textViewDidChange(_ view:UITextView) {
            (view as? TextView)?.invalidateFit()
            (view as? TextView)?.placeholder.isHidden = !view.text.isEmpty
            editor.text = view.text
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
        // Keep the pan installed even for a single line. Switching scrolling
        // off during measurement cancels UIKit’s interactive keyboard gesture.
        view.alwaysBounceVertical = true
        view.showsVerticalScrollIndicator = false
        view.scrollsToTop = false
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
        if view.font != font { view.font = font; view.invalidateFit() }
        if view.placeholder.font != font { view.placeholder.font = font }
        if view.placeholder.text != prompt { view.placeholder.text = prompt; view.invalidateFit(); view.setNeedsLayout() }
        view.accessibilityLabel = "Message"
        view.accessibilityHint = prompt
        view.placeholder.alpha = context.environment.colorSchemeContrast == .increased ? 0.9 : 0.72
        view.receive = receive
        view.complete = complete
        if view.isEditable != context.environment.isEnabled { view.isEditable = context.environment.isEnabled }
        view.alpha = view.isEditable ? 1 : 0.65
        // UITextView derives its text-entry and focus traits from its current
        // editing state. Assigning a copy here freezes that state for VoiceOver.
        view.isUserInteractionEnabled = context.environment.isEnabled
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
            view.invalidateFit()
        } else if !(view.text ?? "").utf8.elementsEqual(text.utf8) && (text.isEmpty || view.markedTextRange == nil) {
            if text.isEmpty { view.unmarkText() }
            view.text = text
            view.invalidateFit()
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
        let minimum = ceil(uiView.font?.lineHeight ?? 22) + 8
        let limit = max(minimum,maximumHeight)
        return CGSize(width:width,height:min(limit,uiView.fittedHeight(width:width)))
    }
}
