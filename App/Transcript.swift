import SwiftUI

struct ToolCall {
    let id: String?
    let name: String
    let arguments: [String:Any]
    var result: String?
    var failed = false
    var note:String?
    var searchPage:WebSearch.Page? {
        guard name == "web_search", !failed, let result else { return nil }
        return try? JSONDecoder().decode(WebSearch.Page.self,from:Data(result.utf8))
    }

    var activity:String {
        switch name {
        case "web_search": return "search"
        case "bash": return "command"
        case "read","write","edit","find","grep","ls": return "files"
        case "browser": return "browser"
        default: return name
        }
    }

    var label: String {
        switch name {
        case "bash": return "Shell command"
        case "read": return "Read file"
        case "write": return "Write file"
        case "edit": return "Edit file"
        case "browser": return "Browser · " + ((arguments["action"] as? String)?.capitalized ?? "Page")
        case "web_search": return "Web search"
        default: return name.capitalized
        }
    }
    var summary: String {
        for key in ["command","path","query","url","pattern","ref"] {
            if let value = arguments[key] as? String { return value }
        }
        return ""
    }
}

struct Line: Identifiable {
    let id: Int
    enum Kind { case user, assistant, activity, shell }
    let kind: Kind
    let text: String
    var steps:[ToolCall] = []
    var command:String?
    var exitCode:Int?
    var photos:[Data] = []
    var reply:ReplyActions?

    static func text(of message:[String:Any]) -> String {
        if let text = message["content"] as? String { return text }
        return (message["content"] as? [[String:Any]] ?? []).compactMap { item -> String? in
            if item["type"] as? String == "image" { return "Photo attachment" }
            return item["text"] as? String
        }.joined(separator:"\n")
    }
    static func add(_ message:[String:Any],to transcript:inout [Line]) {
        switch message["role"] as? String {
        case "assistant":
            let start = transcript.count
            if let blocks = message["content"] as? [[String:Any]] {
                let firstCall = blocks.firstIndex { $0["type"] as? String == "toolCall" }
                var notes = [String]()
                for (index,block) in blocks.enumerated() {
                    if block["type"] as? String == "toolCall", let name = block["name"] as? String {
                        var tool = ToolCall(id:block["id"] as? String,name:name,arguments:block["arguments"] as? [String:Any] ?? [:])
                        if !notes.isEmpty { tool.note = notes.joined(separator:"\n"); notes.removeAll() }
                        appendStep(tool,to:&transcript)
                    } else if block["type"] as? String == "text", let text = block["text"] as? String, !text.isEmpty {
                        if let firstCall, index < firstCall { notes.append(text) }
                        else { transcript.append(Line(id:transcript.count,kind:.assistant,text:text)) }
                    }
                }
            } else if let text = message["content"] as? String, !text.isEmpty { transcript.append(Line(id:transcript.count,kind:.assistant,text:text)) }
            if let error = message["errorMessage"] as? String, !error.isEmpty { transcript.append(Line(id:transcript.count,kind:.assistant,text:error)) }
            else if let last = transcript.indices.last, last >= start, transcript[last].kind == .assistant,
                    ["stop","length"].contains(message["stopReason"] as? String ?? "stop"),
                    transcript[start...].allSatisfy({ $0.kind == .assistant }) {
                let text = transcript[start...].map(\.text).joined(separator:"\n\n")
                var seen = Set<String>()
                let boundary = transcript[..<start].lastIndex { $0.kind == .user || $0.reply != nil }
                let sources = transcript[(boundary.map { $0+1 } ?? 0)..<start].flatMap(\.steps).compactMap(\.searchPage)
                    .flatMap(\.results).filter { seen.insert($0.url).inserted }
                transcript[last].reply = ReplyActions(text:text,sources:sources)
            }
        case "toolResult":
            let result = text(of:message)
            let failed = message["isError"] as? Bool ?? false
            if let id = message["toolCallId"] as? String,
               let group = transcript.lastIndex(where:{ $0.steps.contains(where:{ $0.id == id }) }),
               let step = transcript[group].steps.lastIndex(where:{ $0.id == id }) {
                transcript[group].steps[step].result = result
                transcript[group].steps[step].failed = failed
            } else {
                let tool = ToolCall(id:message["toolCallId"] as? String,name:message["toolName"] as? String ?? "Tool",arguments:[:],result:result,failed:failed)
                appendStep(tool,to:&transcript)
            }
        case "user":
            let blocks = message["content"] as? [[String:Any]] ?? []
            let photos = blocks.compactMap { block -> Data? in
                guard block["type"] as? String == "image", let encoded = block["data"] as? String else { return nil }
                return Data(base64Encoded:encoded)
            }
            let caption = message["content"] as? String ?? blocks.compactMap { $0["text"] as? String }.joined(separator:"\n")
            transcript.append(Line(id:transcript.count,kind:.user,text:caption,photos:photos))
        case "bashExecution": transcript.append(Line(id:transcript.count,kind:.shell,text:message["output"] as? String ?? "",command:message["command"] as? String,exitCode:message["exitCode"] as? Int))
        default: break
        }
    }
    private static func appendStep(_ tool:ToolCall,to transcript:inout [Line]) {
        if let last = transcript.indices.last, transcript[last].kind == .activity, transcript[last].steps.last?.activity == tool.activity {
            transcript[last].steps.append(tool)
        } else { transcript.append(Line(id:transcript.count,kind:.activity,text:"",steps:[tool])) }
    }
}

struct TranscriptLine: View {
    let line: Line
    var onSelection:() -> Void = {}
    let openLink:(URL) -> Void
    var body: some View {
        switch line.kind {
        case .user:
            UserBubble(text:line.text,photos:line.photos)
        case .shell:
            OutputDisclosure(title:"Shell output",text:line.text,command:line.command,exitCode:line.exitCode)
        case .activity: ToolActivity(steps:line.steps,openLink:openLink)
        case .assistant:
            VStack(alignment:.leading,spacing:4) {
                AssistantText(source:line.text,onSelection:onSelection)
                if let reply = line.reply { ReplyFooter(reply:reply,openLink:openLink) }
            }
        }
    }
}

struct UserBubble:View {
    let text:String
    let photos:[Data]
    var body:some View {
        HStack { Spacer(minLength:28)
            VStack(alignment:.trailing,spacing:6) {
                ForEach(photos.indices,id:\.self) { index in
                    if let image = UIImage(data:photos[index]) {
                        Image(uiImage:image).resizable().scaledToFit().frame(maxWidth:180,maxHeight:150)
                            .clipShape(RoundedRectangle(cornerRadius:12)).accessibilityLabel("Attached photo")
                    }
                }
                if !text.isEmpty { Text(verbatim:text).textSelection(.enabled) }
            }.padding(.horizontal,14).padding(.vertical,10).background(.quaternary,in:RoundedRectangle(cornerRadius:17))
        }
    }
}

struct AssistantText: View {
    struct Block:Equatable {
        enum Style { case paragraph, heading, code }
        let style: Style
        let text: String
        var language: String = ""
    }
    let sections:[[Block]]
    let onSelection:() -> Void
    init(source:String,onSelection:@escaping () -> Void = {}) {
        self.onSelection = onSelection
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
            } else if trimmed.isEmpty { flush(.paragraph) }
            else if trimmed.first == "#", let split = trimmed.firstIndex(of:" "), (1...6).contains(trimmed[..<split].count), trimmed[..<split].allSatisfy({ $0 == "#" }) {
                flush(.paragraph); parsed.append(Block(style:.heading,text:String(trimmed[trimmed.index(after:split)...])))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") { lines.append("• " + trimmed.dropFirst(2)) }
            else { lines.append(row) }
        }
        flush(fence == nil ? .paragraph : .code)
        var groups = [[Block]]()
        for block in parsed {
            if block.style != .code, let last = groups.indices.last, groups[last].first?.style != .code { groups[last].append(block) }
            else { groups.append([block]) }
        }
        sections = groups
    }
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            ForEach(sections.indices,id:\.self) { index in
                let block = sections[index][0]
                if block.style == .code {
                    OutputDisclosure(title:block.language.isEmpty ? "Code" : block.language,text:block.text)
                } else {
                    SelectableReply(paragraphs:sections[index],onSelection:onSelection)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

private struct OutputDisclosure: View {
    let title:String
    let text:String
    var command:String?
    var exitCode:Int?
    @State private var open = false
    var body: some View {
        DisclosureGroup(isExpanded:$open) {
            if open {
                VStack(alignment:.leading,spacing:8) {
                    if let command { OutputText(label:"Command",text:command) }
                    OutputText(label:title,text:text)
                }.padding(.leading,8)
            }
        } label: {
            HStack(spacing:6) {
                Text(command != nil ? "Ran command" : (title == "Code" ? title : title + " code")).font(.subheadline.weight(.medium))
                if let exitCode, exitCode != 0 { Text("Exit \(exitCode)").font(.caption).foregroundStyle(.red) }
            }.foregroundStyle(.secondary)
             .accessibilityLabel(command.map { "Ran command, " + $0 } ?? (title == "Code" ? title : title + " code"))
        }.disclosureGroupStyle(TranscriptDisclosure(id:command == nil ? "code-output" : "shell-output"))
    }
}

struct TranscriptDisclosure:DisclosureGroupStyle {
    let id:String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration:Configuration) -> some View {
        VStack(alignment:.leading,spacing:0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration:0.18)) { configuration.isExpanded.toggle() }
            } label: {
                HStack(spacing:8) {
                    configuration.label
                    Image(systemName:"chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary).rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier(id)
             .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded { configuration.content.padding(.bottom,8) }
        }
    }
}

struct OutputText: View {
    let label:String
    let text:String
    @ScaledMetric(relativeTo:.callout) private var lineHeight:CGFloat = 22
    @State private var limit = 12000
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Copy",systemImage:"doc.on.doc") { UIPasteboard.general.string = text }
                    .font(.caption).accessibilityLabel("Copy " + label)
            }
            if text.isEmpty { Text("No output").font(.caption).foregroundStyle(.secondary) }
            else {
                let preview = text.prefix(limit)
                let rows = preview.split(separator:"\n",maxSplits:11,omittingEmptySubsequences:false).count
                SelectableReply(paragraphs:[],literal:String(preview))
                    .frame(height:min(260,CGFloat(max(1,rows))*lineHeight+4)).frame(maxWidth:.infinity,alignment:.leading)
                if preview.endIndex != text.endIndex { Button("Show more output") { limit += 12000 }.font(.caption) }
            }
        }
    }
}
