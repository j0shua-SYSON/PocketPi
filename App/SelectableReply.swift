import SwiftUI
import UIKit

final class PlainCopyTextView:UITextView {
    // Selection auto-scroll can still change a disabled UITextView's bounds.
    // Only the transcript owns scrolling, even with a long URL or code line.
    override var bounds:CGRect {
        get { super.bounds }
        set { super.bounds = CGRect(origin:.zero,size:newValue.size) }
    }
    override var contentOffset:CGPoint {
        get { super.contentOffset }
        set { super.contentOffset = .zero }
    }
    override func copy(_ sender:Any?) {
        let range = selectedRange
        guard range.length > 0,NSMaxRange(range) <= textStorage.length else { super.copy(sender); return }
        UIPasteboard.general.string = (textStorage.string as NSString).substring(with:range)
    }
}

struct SelectableReply:UIViewRepresentable {
    let paragraphs:[AssistantText.Block]
    var literal:String?
    var language = ""
    var maxLines:Int = 0
    var plain = false
    var onSelection:() -> Void = {}

    var openLink:((URL) -> Void)?

    final class Coordinator:NSObject,UITextViewDelegate {
        var paragraphs:[AssistantText.Block]?
        var literal:String?
        var category:UIContentSizeCategory?
        var lineLimit = -1
        var bold = false
        var cachedWidth:CGFloat?
        var cachedSize:CGSize = .zero
        var onSelection:() -> Void = {}
        var openLink:((URL) -> Void)?
        func textView(_ textView:UITextView,primaryActionFor textItem:UITextItem,defaultAction:UIAction) -> UIAction? {
            guard case .link(let url) = textItem.content, let openLink,
                  ["http","https"].contains(url.scheme?.lowercased() ?? "") else { return defaultAction }
            return UIAction { _ in openLink(url) }
        }
        func textViewDidChangeSelection(_ textView:UITextView) {
            if textView.isFirstResponder && textView.selectedRange.length > 0 { onSelection() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context:Context) -> UITextView {
        let view = PlainCopyTextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.scrollsToTop = false
        view.isScrollEnabled = false
        view.bounces = false
        view.textContainer.widthTracksTextView = true
        view.contentInsetAdjustmentBehavior = .never
        view.adjustsFontForContentSizeCategory = true
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        return view
    }
    func updateUIView(_ view:UITextView,context:Context) {
        let coordinator = context.coordinator
        coordinator.onSelection = onSelection
        coordinator.openLink = openLink
        let category = view.traitCollection.preferredContentSizeCategory
        let bold = UIAccessibility.isBoldTextEnabled
        guard coordinator.paragraphs != paragraphs || coordinator.literal != literal || coordinator.category != category || coordinator.lineLimit != maxLines || coordinator.bold != bold else { return }
        coordinator.lineLimit = maxLines; coordinator.bold = bold; coordinator.cachedWidth = nil
        view.linkTextAttributes = [.foregroundColor:UIColor.tintColor,.underlineStyle:NSUnderlineStyle.single.rawValue]
        view.accessibilityTextualContext = literal == nil ? .narrative : .sourceCode
        coordinator.paragraphs = paragraphs
        coordinator.literal = literal
        coordinator.category = category
        view.accessibilityIdentifier = literal == nil ? "assistant-output" : "output-text"
        view.textContainer.maximumNumberOfLines = maxLines
        view.textContainer.lineBreakMode = maxLines > 0 ? .byTruncatingTail : .byWordWrapping
        let content:NSAttributedString
        if let literal {
            let font = UIFontMetrics(forTextStyle:.callout).scaledFont(for:.monospacedSystemFont(ofSize:14,weight:.regular),compatibleWith:view.traitCollection)
            let paragraph = NSMutableParagraphStyle()
            paragraph.baseWritingDirection = .leftToRight
            let code = NSMutableAttributedString(string:literal,attributes:[.font:font,.foregroundColor:UIColor.label,.paragraphStyle:paragraph])
            if SourceHighlight.languages.contains(language.lowercased()) { SourceHighlight.apply(to:code) }
            view.accessibilityTextualContext = .sourceCode
            content = code
        } else { content = formatted(traits:view.traitCollection) }
        let selection = view.selectedRange
        let oldLength = view.textStorage.length
        if oldLength > 0, oldLength <= content.length,
           content.attributedSubstring(from:NSRange(location:0,length:oldLength)).isEqual(to:view.textStorage) {
            view.textStorage.append(content.attributedSubstring(from:NSRange(location:oldLength,length:content.length-oldLength)))
        } else {
            view.textStorage.setAttributedString(content)
            if selection.length > 0 && NSMaxRange(selection) <= content.length { view.selectedRange = selection }
        }
        view.invalidateIntrinsicContentSize()
    }
    func sizeThatFits(_ proposal:ProposedViewSize,uiView:UITextView,context:Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let cache = context.coordinator
        if cache.cachedWidth == width { return cache.cachedSize }
        var height = uiView.sizeThatFits(CGSize(width:width,height:CGFloat.greatestFiniteMagnitude)).height
        if maxLines > 0 {
            let font = uiView.attributedText.length > 0 ? uiView.attributedText.attribute(.font,at:0,effectiveRange:nil) as? UIFont : nil
            height = min(height,(font?.lineHeight ?? 20)*CGFloat(maxLines)+4)
        }
        var used = width
        if plain && literal == nil {
            // Message bubbles hug their text instead of always spanning the column.
            let bounds = uiView.attributedText.boundingRect(with:CGSize(width:width,height:.greatestFiniteMagnitude),options:[.usesLineFragmentOrigin,.usesFontLeading],context:nil)
            used = min(width,ceil(bounds.width) + 2)
        }
        cache.cachedWidth = width; cache.cachedSize = CGSize(width:used,height:ceil(height))
        return cache.cachedSize
    }
    private func formatted(traits:UITraitCollection) -> NSAttributedString {
        let result = NSMutableAttributedString(string:"")
        for block in paragraphs {
            if result.length > 0 { result.append(NSAttributedString(string:"\n")) }
            if plain {
                result.append(NSAttributedString(string:block.text,attributes:[.font:UIFont.preferredFont(forTextStyle:.body,compatibleWith:traits),.foregroundColor:UIColor.label]))
            } else { result.append(ReplyMarkdown.render(block.text,traits:traits)) }
        }
        return result
    }
}

@MainActor enum ReplyMarkdown {
    private static let cache:NSCache<NSString,NSAttributedString> = {
        let values = NSCache<NSString,NSAttributedString>()
        values.totalCostLimit = 4*1024*1024
        return values
    }()
    static func render(_ source:String,traits:UITraitCollection) -> NSAttributedString {
        let cacheKey = (traits.preferredContentSizeCategory.rawValue + (UIAccessibility.isBoldTextEnabled ? ":bold:" : ":") + source) as NSString
        if let cached = cache.object(forKey:cacheKey) { return cached }
        let text = (try? AttributedString(markdown:source,options:.init(interpretedSyntax:.full,failurePolicy:.returnPartiallyParsedIfPossible))) ?? AttributedString(source)
        let output = NSMutableAttributedString(string:"")
        var lastLeaf:Int?, lastRow:Int?, lastList:Int?
        for run in text.runs {
            let parts = run.presentationIntent?.components ?? []
            let leaf = parts.first?.identity
            var heading = 0, depth = 0, ordinal:Int?, listID:Int?, ordered:Bool?, quote = false
            var rowID:Int?, cell:Int?, tableHeader = false, rule = false, codeBlock = false
            for part in parts {
                switch part.kind {
                case .header(let level): heading = level
                case .listItem(let index): if listID == nil { ordinal = index; listID = part.identity }
                case .orderedList: depth += 1; if ordered == nil { ordered = true }
                case .unorderedList: depth += 1; if ordered == nil { ordered = false }
                case .blockQuote: quote = true
                case .tableRow: rowID = part.identity
                case .tableHeaderRow: rowID = part.identity; tableHeader = true
                case .tableCell(let i): cell = i
                case .thematicBreak: rule = true
                case .codeBlock: codeBlock = true
                default: break
                }
            }
            let style:UIFont.TextStyle = heading == 1 ? .title2 : heading == 2 ? .title3 : heading > 0 || tableHeader ? .headline : .body
            let base = UIFont.preferredFont(forTextStyle:style,compatibleWith:traits)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = base.pointSize * 0.12
            paragraph.paragraphSpacing = listID == nil ? base.pointSize * 0.5 : 3
            paragraph.lineBreakStrategy = [.standard,.hangulWordPriority]
            let indent = min(72,CGFloat(depth) * base.pointSize + (quote ? base.pointSize : 0))
            paragraph.headIndent = indent
            paragraph.firstLineHeadIndent = max(0,indent - (listID == nil ? 0 : base.pointSize))
            paragraph.defaultTabInterval = cell == nil ? base.pointSize : 6 * base.pointSize
            let intent = run.inlinePresentationIntent ?? []
            let code = codeBlock || intent.contains(.code)
            var font = code ? UIFont.monospacedSystemFont(ofSize:base.pointSize * 0.92,weight:.regular) : base
            var flags = font.fontDescriptor.symbolicTraits
            if intent.contains(.stronglyEmphasized) || heading > 0 || tableHeader { flags.insert(.traitBold) }
            if intent.contains(.emphasized) || quote { flags.insert(.traitItalic) }
            if let descriptor = font.fontDescriptor.withSymbolicTraits(flags) { font = UIFont(descriptor:descriptor,size:font.pointSize) }
            var attributes:[NSAttributedString.Key:Any] = [.font:font,.foregroundColor:quote ? UIColor.secondaryLabel : UIColor.label,.paragraphStyle:paragraph]
            if heading > 0 { attributes[.accessibilityTextHeadingLevel] = NSNumber(value:heading) }
            if code { attributes[.backgroundColor] = UIColor.tertiarySystemFill }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if leaf != lastLeaf {
                if output.length > 0 {
                    let separator = cell != nil && rowID == lastRow ? "\t" : "\n"
                    output.append(NSAttributedString(string:separator,attributes:[.font:base,.paragraphStyle:paragraph]))
                }
                if let listID,listID != lastList {
                    let marker = ordered == true ? (ordinal ?? 1).formatted() + ". " : "• "
                    output.append(NSAttributedString(string:marker,attributes:attributes))
                }
                lastList = listID; lastLeaf = leaf; lastRow = rowID
            }
            if let link = run.link { attributes[.link] = link; attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            output.append(NSAttributedString(string:rule ? "────" : String(text[run.range].characters),attributes:attributes))
        }
        cache.setObject(output,forKey:cacheKey,cost:output.length*8 + cacheKey.length*2)
        return output
    }
}

private enum SourceHighlight {
    static let languages:Set<String> = ["swift","js","javascript","ts","typescript","python","py","bash","sh","json","c","cpp","rust","go","ruby"]
    static let tokens = try? NSRegularExpression(pattern:#"(?m)(?://|#)[^\n]*|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|\b(?:func|let|var|const|if|else|return|def|class|struct|enum|import|from|for|while|true|false|null|nil|async|await|throw|try|fn|function|export)\b|\b\d+(?:\.\d+)?\b"#)
    static func apply(to text:NSMutableAttributedString) {
        let source = text.string as NSString
        let end = min(source.length,24000)
        tokens?.enumerateMatches(in:text.string,range:NSRange(location:0,length:end)) { match,_,_ in
            guard let range = match?.range else { return }
            let token = source.substring(with:range)
            let color:UIColor
            if token.hasPrefix("#") || token.hasPrefix("//") { color = .secondaryLabel }
            else if token.hasPrefix("\"") || token.hasPrefix("'") { color = strings }
            else if token.first?.isNumber == true { color = numbers }
            else { color = keywords }
            text.addAttribute(.foregroundColor,value:color,range:range)
        }
    }
    /// System red and purple read below 4.5:1 on the light code background; darker light-mode shades keep
    /// the same hues legible, and dark mode keeps the system colours.
    private static func shade(light:UIColor,dark:UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
    private static let strings = shade(light:UIColor(red:0.70,green:0.11,blue:0.13,alpha:1),dark:.systemRed)
    private static let numbers = shade(light:UIColor(red:0.20,green:0.22,blue:0.66,alpha:1),dark:.systemIndigo)
    private static let keywords = shade(light:UIColor(red:0.52,green:0.16,blue:0.58,alpha:1),dark:.systemPurple)
}
