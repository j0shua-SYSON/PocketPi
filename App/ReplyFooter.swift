import SwiftUI

struct ReplyActions {
    let text:String
    let sources:[WebSearch.Hit]
}

struct ReplyFooter:View {
    let reply:ReplyActions
    let openLink:(URL) -> Void
    @State private var copied = false
    @State private var showSources = false
    @Environment(\.horizontalSizeClass) private var widthClass

    var body:some View {
        HStack(spacing:2) {
            Button {
                UIPasteboard.general.string = reply.text
                copied = true
            } label: {
                Image(systemName:copied ? "checkmark" : "doc.on.doc").frame(width:44,height:44)
            }.accessibilityLabel("Copy reply").accessibilityValue(copied ? "Copied" : "")
             .task(id:copied) {
                 if copied {
                     do { try await Task.sleep(for:.seconds(2)); copied = false } catch {}
                 }
             }
            ShareLink(item:reply.text) {
                Image(systemName:"square.and.arrow.up").frame(width:44,height:44)
            }.accessibilityLabel("Share reply")
            if !reply.sources.isEmpty {
                Button { showSources = true } label: {
                    HStack(spacing:5) {
                        Image(systemName:"globe")
                        Text(reply.sources.count == 1 ? "1 source" : "\(reply.sources.count) sources").font(.subheadline)
                    }.padding(.horizontal,6).frame(minHeight:44)
                }.accessibilityIdentifier("reply-sources")
                 .popover(isPresented:$showSources,attachmentAnchor:.rect(.bounds),arrowEdge:.bottom) {
                     NavigationStack {
                         List(reply.sources) { hit in
                             SourceButton(hit:hit) { url in showSources = false; openLink(url) }
                         }.navigationTitle("Search sources").navigationBarTitleDisplayMode(.inline)
                          .toolbar { Button("Done") { showSources = false } }
                     }.frame(idealWidth:widthClass == .regular ? 380 : nil,idealHeight:widthClass == .regular ? 370 : nil)
                      .presentationCompactAdaptation(.sheet).presentationDetents([.medium,.large])
                 }
            }
        }.buttonStyle(.plain).font(.body).foregroundStyle(.secondary)
    }
}

struct SourceButton:View {
    let hit:WebSearch.Hit
    let open:(URL) -> Void
    var body:some View {
        if let link = URL(string:hit.url) {
            Button { open(link) } label: {
                VStack(alignment:.leading,spacing:3) {
                    Text(hit.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(link.host ?? hit.url).font(.caption).foregroundStyle(.secondary)
                    if !hit.snippet.isEmpty { Text(hit.snippet).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
                }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("source-" + hit.url).accessibilityHint("Opens in PocketPi’s browser")
        }
    }
}
