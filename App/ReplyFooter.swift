import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

struct ReplyActions {
    let paragraphs:[String]
    var text:String { paragraphs.joined(separator:"\n\n") }
    let sources:[WebSearch.Hit]
}

private struct SharedReply:Transferable {
    let reply:ReplyActions
    static var transferRepresentation:some TransferRepresentation {
        DataRepresentation(exportedContentType:.plainText) { Data($0.reply.text.utf8) }
    }
}

struct ReplyFooter:View {
    let reply:ReplyActions
    let playbackKey:String
    var regenerate:(() -> Void)?
    let openLink:(URL) -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var showSources = false
    @Environment(\.horizontalSizeClass) private var widthClass

    var body:some View {
        // Every action is a centred 44 pt target; the row shifts left so the first glyph lines up with the text.
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:0))
                                                  : AnyLayout(HStackLayout(spacing:0))
        layout {
            buttons
            sources
        }.font(.body).foregroundStyle(.secondary).padding(.leading,-12)
    }
    private var buttons:some View {
        HStack(spacing:0) {
            CopyAction(title:String(localized:"Copy reply")) {
                let content = NSMutableAttributedString(attributedString:ReplyMarkdown.render(reply.text,traits:UITraitCollection.current))
                let range = NSRange(location:0,length:content.length)
                content.removeAttribute(.foregroundColor,range:range)
                content.removeAttribute(.backgroundColor,range:range)
                var item:[String:Any] = [UTType.utf8PlainText.identifier:content.string]
                if let rtf = try? content.data(from:range,documentAttributes:[.documentType:NSAttributedString.DocumentType.rtf]) { item[UTType.rtf.identifier] = rtf }
                UIPasteboard.general.setItems([item])
            }.contextMenu { Button("Copy as Markdown") { UIPasteboard.general.string = reply.text } }
            ShareLink(item:SharedReply(reply:reply),preview:SharePreview("Pi Reply")) {
                Image(systemName:"square.and.arrow.up").pocketIconTarget()
            }.buttonStyle(PocketPress()).accessibilityLabel("Share reply")
            let reading = ReadAloud.shared.speaking == playbackKey
            Button {
                ReadAloud.shared.toggle(playbackKey,text:ReplyMarkdown.render(reply.text,traits:UITraitCollection.current).string)
            } label: {
                Image(systemName:reading ? "stop.circle" : "speaker.wave.2").contentTransition(.symbolEffect(.replace)).pocketIconTarget()
            }.buttonStyle(PocketPress()).accessibilityLabel(reading ? "Stop Reading" : "Read Aloud")
            if let regenerate {
                // Pi retries by branching into a new chat, so the glyph and label say so.
                Button(action:regenerate) { Image(systemName:"arrow.triangle.branch").pocketIconTarget() }
                    .buttonStyle(PocketPress()).accessibilityLabel("Retry in New Branch")
            }
        }
    }
    @ViewBuilder private var sources:some View {
        if !reply.sources.isEmpty {
            Button { showSources = true } label: {
                HStack(spacing:PocketSpacing.tight) {
                    Image(systemName:"globe")
                    Text("\(reply.sources.count) sources").font(.subheadline)
                }.padding(.horizontal,6).frame(minHeight:44).contentShape(Rectangle())
            }.buttonStyle(PocketPress()).accessibilityIdentifier("reply-sources")
             .popover(isPresented:$showSources,attachmentAnchor:.rect(.bounds),arrowEdge:.bottom) {
                 NavigationStack {
                     List(reply.sources) { hit in
                         SourceButton(hit:hit) { url in showSources = false; openLink(url) }
                     }.navigationTitle("Search Sources").navigationBarTitleDisplayMode(.inline)
                      .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { showSources = false } } }
                 }.frame(idealWidth:widthClass == .regular ? 380 : nil,idealHeight:widthClass == .regular ? 370 : nil)
                  .presentationCompactAdaptation(.sheet).presentationDetents(textSize.isAccessibilitySize ? [.large] : [.medium,.large])
             }
        }
    }
}

struct SourceButton:View {
    let hit:WebSearch.Hit
    let open:(URL) -> Void
    var body:some View {
        if let link = URL(string:hit.url) {
            Button { open(link) } label: {
                VStack(alignment:.leading,spacing:PocketSpacing.tight) {
                    Text(hit.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(link.host ?? hit.url).font(.caption).foregroundStyle(.secondary)
                    if !hit.snippet.isEmpty { Text(hit.snippet).font(.footnote).foregroundStyle(.secondary).adaptiveLines(2) }
                }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("source-" + hit.url).accessibilityHint("Opens the page in PocketPi’s browser.")
        }
    }
}

struct CopyAction:View {
    let title:String
    var leading = false
    let copy:() -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false
    @State private var copyCount = 0
    var body:some View {
        Button {
            copy()
            copyCount += 1
            PocketFeedback.announce(String(localized:"Copied"))
            withAnimation(reduceMotion ? nil : .snappy(duration:0.2)) { copied = true }
        } label: {
            Image(systemName:copied ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
                .frame(minWidth:44,minHeight:44,alignment:leading ? .leading : .center)
                .contentShape(Rectangle())
        }.buttonStyle(PocketPress()).accessibilityLabel(title)
         .accessibilityValue(copied ? String(localized:"Copied") : "")
         .haptic(.success,trigger:copyCount)
         .task(id:copyCount) {
             guard copied else { return }
             do { try await Task.sleep(for:.seconds(2)); withAnimation(reduceMotion ? nil : .snappy(duration:0.2)) { copied = false } } catch {}
         }
    }
}
