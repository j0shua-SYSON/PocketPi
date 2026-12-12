import SwiftUI
import CryptoKit

/// The transcript keeps mapped photos and a preview of large outputs. The session
/// file stays authoritative if the OS reclaims a cached representation.
private enum TranscriptCache {
    static let directory = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("Transcript")
    static func store(_ data:Data) -> URL? {
        let name = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        let url = directory.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            if !FileManager.default.fileExists(atPath:url.path) { try data.write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication]) }
            return url
        } catch { return nil }
    }
    static func photo(_ encoded:String) -> Data? {
        guard let bytes = Data(base64Encoded:encoded) else { return nil }
        return store(bytes).flatMap { try? Data(contentsOf:$0,options:.alwaysMapped) } ?? bytes
    }
}

struct ToolCall {
    let id: String?
    let name: String
    let arguments: [String:Any]
    private(set) var result:String?
    private(set) var outputFile:URL?
    private(set) var searchPage:WebSearch.Page?
    let argumentText:String?
    var failed:Bool
    var note:String?
    var exitCode:Int?
    var photos:[Data]
    var progress:String?
    init(id:String?,name:String,arguments:[String:Any],result:String? = nil,failed:Bool = false,note:String? = nil,exitCode:Int? = nil,photos:[Data] = []) {
        self.id = id; self.name = name; self.arguments = arguments
        self.failed = failed; self.note = note; self.exitCode = exitCode; self.photos = photos
        if !arguments.isEmpty && !["bash","write","edit","web_search"].contains(name),
           let data = try? JSONSerialization.data(withJSONObject:arguments,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) {
            argumentText = String(decoding:data,as:UTF8.self)
        } else { argumentText = nil }
        setResult(result)
    }
    mutating func setResult(_ value:String?) {
        result = value; outputFile = nil; searchPage = nil
        guard let value else { return }
        if name == "web_search" && !failed { searchPage = try? JSONDecoder().decode(WebSearch.Page.self,from:Data(value.utf8)) }
        if value.utf8.count > 32000, let url = TranscriptCache.store(Data(value.utf8)) { outputFile = url; result = String(value.prefix(4000)) }
    }
    var label: String {
        switch name {
        case "bash": return "Shell command"
        case "read": return "Read file"
        case "write": return "Write file"
        case "edit": return "Edit file"
        case "browser": return "Browser · " + ((arguments["action"] as? String)?.capitalized ?? "Page")
        case "web_search": return "Web Search"
        case "grep": return "Search file contents"
        case "find": return "Find files"
        case "ls": return "List directory"
        default: return name.replacingOccurrences(of:"_",with:" ")
        }
    }
    var summary: String {
        if name == "browser", let value = result, let bytes = value.data(using:.utf8), let json = try? JSONSerialization.jsonObject(with:bytes) as? [String:Any] {
            if let title = json["title"] as? String, !title.isEmpty { return title }
            if let url = json["url"] as? String { return URL(string:url)?.host ?? url }
        }
        for key in ["command","path","query","url","pattern","ref"] {
            if let value = arguments[key] as? String { return value }
        }
        return ""
    }
}

struct Line: Identifiable {
    let id: Int
    enum Kind { case user, assistant, activity, summary, failure, notice }
    let kind: Kind
    let text: String
    var entryID: String?
    var wireText: String?
    var heading:String? = nil
    var steps:[ToolCall] = []
    var photos:[Data] = []
    var files:[String] = []
    var deliveryID:String?
    var wasStopped = false
    var reply:ReplyActions?
    var authorModel:String?
    var truncated = false

    static func text(of message:[String:Any]) -> String {
        if let text = message["content"] as? String { return text }
        return (message["content"] as? [[String:Any]] ?? []).compactMap { item -> String? in
            if item["type"] as? String == "image" { return String(localized:"Image") }
            return item["text"] as? String
        }.joined(separator:"\n")
    }
    static func userText(_ message:[String:Any]) -> String {
        message["content"] as? String ?? (message["content"] as? [[String:Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator:"\n")
    }
    static func addEntry(_ entry:[String:Any],to transcript:inout [Line]) {
        switch entry["type"] as? String {
        case "message":
            if let message = entry["message"] as? [String:Any] {
                let start = transcript.count; add(message,to:&transcript)
                for i in start..<transcript.count { transcript[i].entryID = entry["id"] as? String }
            }
        case "compaction","branch_summary":
            let heading = entry["type"] as? String == "compaction" ? "Earlier messages summarized" : "Branch summary"
            transcript.append(Line(id:transcript.count,kind:.summary,text:entry["summary"] as? String ?? "",heading:heading))
        case "custom_message":
            if entry["display"] as? Bool == true {
                transcript.append(Line(id:transcript.count,kind:.notice,text:text(of:entry),heading:entry["customType"] as? String))
            }
        default: break
        }
    }
    static func add(_ message:[String:Any],to transcript:inout [Line]) {
        switch message["role"] as? String {
        case "assistant":
            let start = transcript.count
            if let blocks = message["content"] as? [[String:Any]] {
                // Reasoning that leads into a tool call travels with that step, so a run of tool calls stays one
                // activity group instead of alternating with standalone "Reasoning" rows.
                var thought:String?
                func flushThought() {
                    if let pending = thought { transcript.append(Line(id:transcript.count,kind:.summary,text:pending,heading:String(localized:"Reasoning"))) }
                    thought = nil
                }
                for block in blocks {
                    if block["type"] as? String == "toolCall", let name = block["name"] as? String {
                        var tool = ToolCall(id:block["id"] as? String,name:name,arguments:block["arguments"] as? [String:Any] ?? [:])
                        tool.note = thought; thought = nil
                        appendStep(tool,to:&transcript)
                    } else if block["type"] as? String == "thinking", let text = block["thinking"] as? String, !text.isEmpty {
                        thought = thought.map { $0 + "\n\n" + text } ?? text
                    } else if block["type"] as? String == "text", let text = block["text"] as? String, !text.isEmpty {
                        flushThought()
                        transcript.append(Line(id:transcript.count,kind:.assistant,text:text,authorModel:message["model"] as? String))
                    }
                }
                flushThought()
            } else if let text = message["content"] as? String, !text.isEmpty { transcript.append(Line(id:transcript.count,kind:.assistant,text:text)) }
            if message["stopReason"] as? String == "aborted" { transcript.append(Line(id:transcript.count,kind:.notice,text:"Pi stopped before finishing.",heading:"Stopped",wasStopped:true)) }
            else if let error = message["errorMessage"] as? String, !error.isEmpty { transcript.append(Line(id:transcript.count,kind:.failure,text:error)) }
            else if let last = transcript.indices.last, last >= start, transcript[last].kind == .assistant,
                    ["stop","length"].contains(message["stopReason"] as? String ?? "stop"),
                    !transcript[start...].contains(where:{ $0.kind == .activity }) {
                let paragraphs = transcript[start...].filter { $0.kind == .assistant }.map(\.text)
                var seen = Set<String>()
                let boundary = transcript[..<start].lastIndex { $0.kind == .user || $0.reply != nil }
                let sources = transcript[(boundary.map { $0+1 } ?? 0)..<start].flatMap(\.steps).compactMap(\.searchPage)
                    .flatMap(\.results).filter { seen.insert($0.url).inserted }
                transcript[last].reply = ReplyActions(paragraphs:paragraphs,sources:sources)
                transcript[last].truncated = message["stopReason"] as? String == "length"
            } else if start == transcript.count && message["stopReason"] as? String != "toolUse" {
                transcript.append(Line(id:start,kind:.notice,text:"Pi returned no text.",heading:"Empty response"))
            }
        case "toolResult":
            let result = message["content"] as? String ?? (message["content"] as? [[String:Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator:"\n")
            let photos = (message["content"] as? [[String:Any]] ?? []).compactMap { block -> Data? in
                guard block["type"] as? String == "image", let encoded = block["data"] as? String else { return nil }
                return TranscriptCache.photo(encoded)
            }
            let failed = message["isError"] as? Bool ?? false
            if let id = message["toolCallId"] as? String,
               let group = transcript.lastIndex(where:{ $0.steps.contains(where:{ $0.id == id }) }),
               let step = transcript[group].steps.lastIndex(where:{ $0.id == id }) {
                transcript[group].steps[step].setResult(result)
                transcript[group].steps[step].failed = failed
                transcript[group].steps[step].photos = photos
            } else {
                let tool = ToolCall(id:message["toolCallId"] as? String,name:message["toolName"] as? String ?? "Tool",arguments:[:],result:result,failed:failed,photos:photos)
                appendStep(tool,to:&transcript)
            }
        case "user":
            let blocks = message["content"] as? [[String:Any]] ?? []
            let photos = blocks.compactMap { block -> Data? in
                guard block["type"] as? String == "image", let encoded = block["data"] as? String else { return nil }
                return TranscriptCache.photo(encoded)
            }
            let caption = message["content"] as? String ?? blocks.compactMap { $0["text"] as? String }.joined(separator:"\n")
            var parts = caption.components(separatedBy:"\n")
            var files: [String] = []
            while let last = parts.last, last.hasPrefix("Attached file: /workspace/") || last.hasPrefix("Attached file: /mnt/") {
                files.append((last as NSString).lastPathComponent)
                parts.removeLast()
            }
            transcript.append(Line(id:transcript.count,kind:.user,text:parts.joined(separator:"\n"),wireText:caption,photos:photos,files:Array(files.reversed())))
        case "bashExecution":
            let code = message["exitCode"] as? Int
            let step = ToolCall(id:nil,name:"bash",arguments:["command":message["command"] as? String ?? ""],
                                result:message["output"] as? String ?? "",failed:(code ?? 0) != 0,exitCode:code)
            appendStep(step,to:&transcript)
        default: break
        }
    }
    static func activityIndex(in transcript:[Line],after lowerBound:Int = 0) -> Int? {
        for index in transcript.indices.reversed() {
            let line = transcript[index]
            if index < lowerBound || line.kind != .activity || line.reply != nil { return nil }
            if line.kind == .activity { return index }
        }
        return nil
    }
    static func appendStep(_ tool:ToolCall,to transcript:inout [Line]) {
        if let id = tool.id, transcript.suffix(3).contains(where:{ $0.steps.contains { $0.id == id } }) { return }
        if let index = activityIndex(in:transcript) {
            transcript[index].steps.append(tool)
        } else { transcript.append(Line(id:transcript.count,kind:.activity,text:"",steps:[tool])) }
    }
}

extension Line {
    /// Whether any step in this group wrote or edited the Live Canvas.
    var touchesCanvas:Bool {
        kind == .activity && steps.contains { step in
            ["write","edit"].contains(step.name) && !step.failed && ((step.arguments["path"] as? String) ?? "").contains(".pocketpi/canvas/")
        }
    }
    var rotorLabel:String {
        let excerpt = String((reply?.text ?? text).prefix(80))
        if kind == .user { return String(localized:"You") + ". " + excerpt }
        if kind == .activity { return steps.first?.name ?? String(localized:"Activity") }
        return excerpt.isEmpty ? (heading ?? String(localized:"Reply")) : excerpt
    }
}

/// One result per occurrence. Keep the field and its range so that even a match
/// beyond a truncated preview has enough context to read in the find bar.
struct TranscriptMatch {
    let row:Int
    let step:Int?
    let source:String
    let range:Range<String.Index>

    var excerpt:AttributedString {
        let start = source.index(range.lowerBound,offsetBy:-24,limitedBy:source.startIndex) ?? source.startIndex
        let end = source.index(range.upperBound,offsetBy:42,limitedBy:source.endIndex) ?? source.endIndex
        func part(_ slice:Substring) -> AttributedString {
            AttributedString(String(slice).replacingOccurrences(of:"\n",with:" "))
        }
        var value = part(source[start..<range.lowerBound])
        var hit = part(source[range])
        hit.backgroundColor = Color.yellow.opacity(0.5)
        value.append(hit)
        value.append(part(source[range.upperBound..<end]))
        return value
    }

    static func find(_ query:String,in lines:[Line]) -> [TranscriptMatch] {
        guard !query.isEmpty else { return [] }
        var found:[TranscriptMatch] = []
        func scan(_ source:String,row:Int,step:Int? = nil) {
            var start = source.startIndex
            while start < source.endIndex, !Task.isCancelled,
                  let range = source.range(of:query,options:[.caseInsensitive,.diacriticInsensitive],range:start..<source.endIndex),
                  range.upperBound > start {
                found.append(TranscriptMatch(row:row,step:step,source:source,range:range))
                start = range.upperBound
            }
        }
        for (i,line) in lines.enumerated() {
            if Task.isCancelled { break }
            scan(line.text,row:i)
            for (j,tool) in line.steps.enumerated() {
                scan(tool.summary,row:i,step:j)
                if let result = tool.result { scan(result,row:i,step:j) }
            }
        }
        return found
    }
}

struct TranscriptLine: View {
    let line: Line
    let conversationID:String
    var searchTerm = ""
    var working = false
    var expanded:Binding<Bool> = .constant(false)
    var onSelection:() -> Void = {}
    var continueReply:(() -> Void)?
    var branch:(() -> Void)?
    /// Undo Pi's file changes since this message and continue from it in a new branch.
    var rewind:(() -> Void)? = nil
    var regenerate:(() -> Void)?
    var openFile:((String) -> Void)?
    var memory:DisclosureMemory?
    /// The display name of the model that wrote this reply, when known.
    var authorName:String? = nil
    /// For a step that wrote the Live Canvas: shows it.
    var openCanvas:(() -> Void)? = nil
    @State private var selectingText = false
    let openLink:(URL) -> Void
    var body: some View {
        // Only user messages get a whole-row menu: on replies it fought the text view's own long-press selection.
        content
            .contextMenu {
                if line.kind == .user {
                    Button("Copy",systemImage:"doc.on.doc") { UIPasteboard.general.string = line.text }
                    Button("Select Text",systemImage:"selection.pin.in.out") { selectingText = true }
                    if let branch { Button("Edit in New Branch",systemImage:"arrow.triangle.branch") { branch() } }
                    if let rewind { Button("Rewind to Here…",systemImage:"clock.arrow.circlepath") { rewind() } }
                }
            }
            .sheet(isPresented:$selectingText) { SelectionSheet(text:line.reply?.text ?? line.text) }
    }
    @ViewBuilder private var summary:some View {
        let title = line.heading ?? String(localized:"Summary")
        let details = Group {
            if line.heading == String(localized:"Reasoning") { Text(verbatim:line.text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
            else { AssistantText(source:line.text,openLink:openLink) }
        }
        if let memory {
            DisclosureGroup(isExpanded:memory.binding("summary.\(line.id)")) { details } label: { Text(verbatim:title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary) }
                .disclosureGroupStyle(TranscriptDisclosure(id:"history-summary"))
        } else {
            DisclosureGroup { details } label: { Text(verbatim:title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary) }
                .disclosureGroupStyle(TranscriptDisclosure(id:"history-summary"))
        }
    }
    @ViewBuilder private var content:some View {
        switch line.kind {
        case .summary: summary
        case .failure:
            VStack(alignment:.leading,spacing:PocketSpacing.small) {
                IssueLabel(Notebook.describeFailure(line.text) ?? String(localized:"Pi’s response was interrupted. Try again or choose another model."))
                ErrorDetails(detail:line.text)
                if let regenerate { Button("Retry in New Branch",systemImage:"arrow.triangle.branch",action:regenerate).buttonStyle(.bordered) }
            }
        case .notice:
            VStack(alignment:.leading,spacing:PocketSpacing.tight) {
                Text(verbatim:line.heading ?? String(localized:"Extension")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim:line.text).textSelection(.enabled)
                if line.wasStopped,let continueReply { Button("Continue",action:continueReply).buttonStyle(.bordered).padding(.top,PocketSpacing.tight) }
            }
        case .user:
            UserBubble(text:line.text,photos:line.photos,files:line.files,revealingMatch:!searchTerm.isEmpty).accessibilityElement(children:.contain).accessibilityLabel("Your message").accessibilityInputLabels(["Your message"])
        case .activity:
            VStack(alignment:.leading,spacing:0) {
                ToolActivity(steps:line.steps,working:working,expanded:expanded,openFile:openFile,memory:memory,revealingMatch:!searchTerm.isEmpty,openLink:openLink)
                if let openCanvas, !working {
                    Button(action:openCanvas) {
                        Label("Open Canvas",systemImage:"rectangle.on.rectangle")
                            .font(.subheadline.weight(.medium)).padding(.horizontal,PocketSpacing.control).frame(minHeight:34)
                            .background(PocketFill.inset,in:Capsule()).frame(minHeight:44).contentShape(Capsule())
                    }.buttonStyle(.plain).foregroundStyle(.tint).accessibilityIdentifier("open-canvas")
                }
            }
        case .assistant:
            VStack(alignment:.leading,spacing:PocketSpacing.tight) {
                AssistantText(source:line.text,onSelection:onSelection,openLink:openLink,memory:memory,searchTerm:searchTerm,key:"line.\(line.id)")
                if line.truncated {
                    Label("Reply reached the output limit",systemImage:"text.badge.minus").font(.footnote).foregroundStyle(.secondary)
                    if let continueReply { Button("Continue Response",action:continueReply).buttonStyle(.bordered) }
                }
                if let reply = line.reply {
                    ReplyFooter(reply:reply,playbackKey:conversationID + "/" + (line.entryID ?? String(line.id)),regenerate:regenerate,openLink:openLink)
                    if let name = authorName ?? line.authorModel { Text(verbatim:name).font(.caption2).foregroundStyle(.tertiary) }
                }
            }.accessibilityElement(children:.contain)
        }
    }
}

struct UserBubble:View {
    let text:String
    let photos:[Data]
    var files:[String] = []
    var revealingMatch = false
    @State private var expanded = false
    var body:some View {
        HStack {
            Spacer(minLength:28)
            VStack(alignment:.trailing,spacing:PocketSpacing.small) {
                ForEach(photos.indices,id:\.self) { index in ChatPhoto(data:photos[index]) }
                ForEach(files.indices,id:\.self) { index in Label(files[index],systemImage:"doc").font(.subheadline) }
                if !text.isEmpty {
                    let shortened = !revealingMatch && !expanded && text.count > 1600
                    SelectableReply(paragraphs:[.init(style:.paragraph,text:shortened ? String(text.prefix(1000)) + "…" : text)],plain:true)
                    if !revealingMatch && text.count > 1600 {
                        Button { expanded.toggle() } label: {
                            Text(expanded ? "Show Less" : "Show Full Message").font(.footnote.weight(.medium)).frame(minHeight:44).contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(.tint)
                    }
                }
            }.padding(.horizontal,14).padding(.vertical,10)
             .background(PocketFill.selected,in:RoundedRectangle(cornerRadius:PocketCorner.control,style:.continuous))
             .frame(maxWidth:480,alignment:.trailing)
        }
    }

}

struct AssistantText: View {
    struct Block:Equatable {
        enum Style { case paragraph, heading, code }
        let style: Style
        let text: String
        var language: String = ""
        var streamingFence = false
    }
    private final class CachedSections:NSObject {
        let sections:[[Block]]
        init(_ sections:[[Block]]) { self.sections = sections }
    }
    private static let parseCache:NSCache<NSString,CachedSections> = {
        let cache = NSCache<NSString,CachedSections>(); cache.totalCostLimit = 3*1024*1024; return cache
    }()
    let sections:[[Block]]
    let memory:DisclosureMemory?
    let key:String
    let onSelection:() -> Void
    let openLink:((URL) -> Void)?
    let searchTerm:String
    init(source:String,onSelection:@escaping () -> Void = {},openLink:((URL) -> Void)? = nil,memory:DisclosureMemory? = nil,searchTerm:String = "",key:String = "") {
        self.searchTerm = searchTerm
        self.memory = memory; self.key = key
        self.openLink = openLink
        self.onSelection = onSelection
        let cacheKey = source as NSString
        if let cached = Self.parseCache.object(forKey:cacheKey) { sections = cached.sections; return }
        var parsed:[Block] = [], lines:[String] = []
        var fence:String?
        var language = ""
        func flush(_ style:Block.Style) {
            if !lines.isEmpty { parsed.append(Block(style:style,text:lines.joined(separator:"\n"),language:language)); lines.removeAll() }
        }
        for row in source.components(separatedBy:"\n") {
            let trimmed = row.trimmingCharacters(in:.whitespaces)
            if let marker = fence {
                if trimmed.hasPrefix(marker) && trimmed.dropFirst(marker.count).allSatisfy({ $0 == marker.first }) {
                    flush(.code); fence = nil; language = ""
                } else { lines.append(row) }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush(.paragraph); let marker = trimmed.prefix { $0 == trimmed.first }; fence = String(marker)
                language = String(trimmed.dropFirst(marker.count).prefix(while:{ !$0.isWhitespace })).prefix(35).description
            } else { lines.append(row) }
        }
        flush(fence == nil ? .paragraph : .code)
        if fence != nil, let last = parsed.indices.last { parsed[last].streamingFence = true }
        var groups = [[Block]]()
        for block in parsed {
            if block.style != .code, let last = groups.indices.last, groups[last].first?.style != .code { groups[last].append(block) }
            else { groups.append([block]) }
        }
        sections = groups
        Self.parseCache.setObject(CachedSections(groups),forKey:cacheKey,cost:cacheKey.length*4)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:PocketSpacing.small) {
            ForEach(sections.indices,id:\.self) { index in
                let block = sections[index][0]
                if block.style == .code {
                    OutputDisclosure(title:block.language.isEmpty ? "Code" : block.language,text:block.text,streaming:block.streamingFence,stored:memory?.binding(key + ".code." + String(index),initial:!searchTerm.isEmpty && block.text.localizedStandardContains(searchTerm)))
                } else {
                    SelectableReply(paragraphs:sections[index],onSelection:onSelection,openLink:openLink)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

private struct OutputDisclosure: View {
    let title:String
    let text:String
    let streaming:Bool
    let stored:Binding<Bool>?
    @State private var local = false
    private var expanded:Bool { stored?.wrappedValue ?? local }
    var body:some View {
        let rows = text.split(separator:"\n",omittingEmptySubsequences:false)
        let long = !streaming && rows.count > 20
        VStack(alignment:.leading,spacing:0) {
            OutputText(label:title,text:text,maxLines:0,previewLines:long && !expanded ? 12 : nil)
            if long {
                Button { if let stored { stored.wrappedValue.toggle() } else { local.toggle() } } label: {
                    Label(expanded ? "Show Fewer Lines" : "Show All \(rows.count) Lines",systemImage:expanded ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.medium)).frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.tint)
            }
        }.accessibilityIdentifier("code-output")
    }
}

struct TranscriptDisclosure:DisclosureGroupStyle {
    let id:String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration:Configuration) -> some View {
        VStack(alignment:.leading,spacing:0) {
            Button {
                withAnimation(.pocketLayout(reduceMotion)) { configuration.isExpanded.toggle() }
            } label: {
                // Top-aligned with fixed padding, so the first line sits at the same height whether the label
                // wraps or not; the timeline dot beside tool steps lines up with it.
                HStack(alignment:.firstTextBaseline,spacing:PocketSpacing.small) {
                    configuration.label
                    Image(systemName:"chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary).rotationEffect(.degrees(configuration.isExpanded ? 90 : 0)).accessibilityHidden(true)
                }.padding(.vertical,11).frame(maxWidth:.infinity,minHeight:44,alignment:.topLeading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier(id)
             .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded { configuration.content.padding(.bottom,8) }
        }
    }
}

private struct SelectionSheet:View {
    let text:String
    var monospaced = false
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack { ScrollView {
            Group {
                if monospaced { SelectableReply(paragraphs:[],literal:text) } else { SelectableReply(paragraphs:[.init(style:.paragraph,text:text)]) }
            }.padding()
        }
            .navigationTitle("Select Text").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } } }
        }
    }
}
struct OutputText: View {
    let label:String
    let text:String
    /// Visual lines shown before "Show All Output"; 0 shows everything (code blocks collapse by source line instead).
    var maxLines = 12
    var previewLines:Int? = nil
    private var preview:String {
        guard let previewLines else { return text }
        return text.split(separator:"\n",maxSplits:previewLines,omittingEmptySubsequences:false).prefix(previewLines).joined(separator:"\n")
    }
    @ScaledMetric(relativeTo:.callout) private var lineHeight:CGFloat = 22
    @State private var limit = 4000
    @State private var showAll = false
    private var copyLabel:String {
        if label.contains("/") { return String(localized:"Copy file contents") }
        return switch label {
        case "Code": String(localized:"Copy code")
        case "Error": String(localized:"Copy error output")
        case "Result": String(localized:"Copy result")
        case "Command": String(localized:"Copy command")
        case "Removed": String(localized:"Copy removed text")
        case "Added": String(localized:"Copy added text")
        case "Arguments": String(localized:"Copy arguments")
        default: String(localized:"Copy \(displayLabel) code")
        }
    }
    private var displayLabel:String {
        ["swift":"Swift","js":"JavaScript","javascript":"JavaScript","ts":"TypeScript","typescript":"TypeScript","python":"Python","py":"Python","json":"JSON","bash":"Bash","sh":"Shell","html":"HTML","css":"CSS","rust":"Rust","go":"Go","ruby":"Ruby","c":"C","cpp":"C++"][label.lowercased()] ?? label
    }
    private var capped:Bool {
        preview.utf8.count > limit && preview.count > limit || maxLines > 0 && (text.count > 600 || text.split(separator:"\n",maxSplits:maxLines,omittingEmptySubsequences:false).count > maxLines)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:PocketSpacing.tight) {
            HStack(spacing:PocketSpacing.small) {
                Text(verbatim:displayLabel).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:0)
                CopyAction(title:copyLabel) { UIPasteboard.general.string = text }
            }.padding(.leading,PocketSpacing.small)
            if text.isEmpty { Text("No output").font(.caption).foregroundStyle(.secondary).padding([.horizontal,.bottom],PocketSpacing.small) }
            else {
                SelectableReply(paragraphs:[],literal:String(preview.prefix(limit)),language:label,maxLines:maxLines)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,PocketSpacing.small).padding(.bottom,capped ? 0 : PocketSpacing.small)
                if capped {
                    Button { showAll = true } label: {
                        Text("Show All Output").font(.footnote.weight(.medium)).frame(maxWidth:.infinity,minHeight:40,alignment:.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(.tint).padding(.horizontal,PocketSpacing.small)
                }
            }
        }.sheet(isPresented:$showAll) { SelectionSheet(text:text,monospaced:true) }
         .background(PocketFill.inset,in:RoundedRectangle(cornerRadius:PocketCorner.thumbnail,style:.continuous))
    }
}
