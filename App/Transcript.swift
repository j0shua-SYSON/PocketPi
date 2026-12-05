import SwiftUI

struct ToolCall {
    let id: String?
    let name: String
    let arguments: [String:Any]
    var result: String?
    var failed = false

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
    var symbol: String {
        switch name {
        case "bash": return "terminal"
        case "browser": return "safari"
        case "web_search": return "magnifyingglass"
        case "read": return "doc.text"
        case "edit","write": return "square.and.pencil"
        default: return "wrench.and.screwdriver"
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
    enum Kind { case user, assistant, tool, shell }
    let kind: Kind
    let text: String
    var call: ToolCall?
    var command:String?
    var exitCode:Int?
    var photos:[Data] = []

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
            if let blocks = message["content"] as? [[String:Any]] {
                for block in blocks {
                    if block["type"] as? String == "toolCall", let name = block["name"] as? String {
                        let tool = ToolCall(id:block["id"] as? String,name:name,arguments:block["arguments"] as? [String:Any] ?? [:])
                        transcript.append(Line(id:transcript.count,kind:.tool,text:"",call:tool))
                    } else if block["type"] as? String == "text", let text = block["text"] as? String, !text.isEmpty {
                        transcript.append(Line(id:transcript.count,kind:.assistant,text:text))
                    }
                }
            } else if let text = message["content"] as? String, !text.isEmpty { transcript.append(Line(id:transcript.count,kind:.assistant,text:text)) }
            if let error = message["errorMessage"] as? String, !error.isEmpty { transcript.append(Line(id:transcript.count,kind:.assistant,text:error)) }
        case "toolResult":
            let result = text(of:message)
            let failed = message["isError"] as? Bool ?? false
            if let id = message["toolCallId"] as? String, let row = transcript.lastIndex(where:{ $0.call?.id == id }) {
                transcript[row].call?.result = result
                transcript[row].call?.failed = failed
            } else {
                transcript.append(Line(id:transcript.count,kind:.tool,text:"",call:ToolCall(id:nil,name:message["toolName"] as? String ?? "Tool",arguments:[:],result:result,failed:failed)))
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
}

struct TranscriptLine: View {
    let line: Line
    let openLink:(URL) -> Void
    var body: some View {
        switch line.kind {
        case .user:
            UserBubble(text:line.text,photos:line.photos)
        case .shell:
            OutputDisclosure(title:"Shell output",symbol:"terminal",text:line.text,command:line.command,exitCode:line.exitCode)
        case .tool:
            if let tool = line.call { ToolRow(tool:tool,openLink:openLink) }
        case .assistant: AssistantText(source:line.text)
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

private struct ToolRow: View {
    let tool: ToolCall
    let openLink:(URL) -> Void
    @State private var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded:$expanded) {
            if expanded { VStack(alignment:.leading,spacing:8) {
                if tool.name != "web_search", !tool.arguments.isEmpty, JSONSerialization.isValidJSONObject(tool.arguments),
                   let data = try? JSONSerialization.data(withJSONObject:tool.arguments,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) {
                    OutputText(label:"Arguments",text:String(decoding:data,as:UTF8.self))
                }
                if let result = tool.result {
                    if tool.name == "web_search", !tool.failed, let page = try? JSONDecoder().decode(WebSearch.Page.self,from:Data(result.utf8)) {
                        Text(page.provider).font(.caption).foregroundStyle(.secondary)
                        if page.results.isEmpty { Text("No results").font(.subheadline) }
                        ForEach(page.results) { hit in
                            if let link = URL(string:hit.url) {
                                Button { openLink(link) } label: {
                                    VStack(alignment:.leading,spacing:2) {
                                        Text(hit.title).font(.subheadline.weight(.semibold))
                                        Text(link.host ?? hit.url).font(.caption).foregroundStyle(.secondary)
                                        Text(hit.snippet).font(.footnote).lineLimit(2).foregroundStyle(.secondary)
                                    }.frame(maxWidth:.infinity,alignment:.leading)
                                }.buttonStyle(.plain).accessibilityHint("Opens in PocketPi’s browser")
                            }
                        }
                    } else { OutputText(label:tool.failed ? "Error" : "Result",text:result) }
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(.top,6) }
        } label: {
            HStack(spacing:9) {
                Image(systemName:tool.symbol).foregroundStyle(.secondary)
                VStack(alignment:.leading,spacing:2) {
                    Text(tool.label).font(.subheadline.weight(.medium))
                    if !tool.summary.isEmpty { Text(verbatim:tool.summary).font(.caption.monospaced()).lineLimit(1).foregroundStyle(.secondary) }
                    if tool.failed, let message = tool.result { Text(verbatim:message).font(.caption).lineLimit(2).foregroundStyle(.red) }
                }
                Spacer()
                if tool.failed { Image(systemName:"exclamationmark.circle").foregroundStyle(.red).accessibilityLabel("Failed") }
            }.contentShape(Rectangle())
        }.disclosureGroupStyle(TranscriptDisclosure(id:"tool-" + tool.name)).padding(.horizontal,12).padding(.vertical,3)
         .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:12))
    }
}

struct AssistantText: View {
    struct Block {
        enum Style { case paragraph, heading, code }
        let style: Style
        let text: String
        var language: String = ""
    }
    let blocks:[Block]
    init(source:String) {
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
        blocks = parsed
    }
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            ForEach(blocks.indices,id:\.self) { index in
                let block = blocks[index]
                if block.style == .code {
                    OutputDisclosure(title:block.language.isEmpty ? "Code" : block.language,symbol:"chevron.left.forwardslash.chevron.right",text:block.text)
                } else {
                    let text = (try? AttributedString(markdown:block.text,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(block.text)
                    Text(text).font(block.style == .heading ? .headline : .body).lineSpacing(3).textSelection(.enabled)
                        .accessibilityAddTraits(block.style == .heading ? .isHeader : [])
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

private struct OutputDisclosure: View {
    let title:String
    let symbol:String
    let text:String
    var command:String?
    var exitCode:Int?
    @State private var open = false
    var body: some View {
        DisclosureGroup(isExpanded:$open) {
            if open { OutputText(label:title,text:text).padding(.top,5) }
        } label: {
            HStack {
                VStack(alignment:.leading,spacing:3) {
                    Label(title,systemImage:symbol).font(.subheadline.weight(.medium))
                    if let command { Text(verbatim:command).font(.caption.monospaced()).lineLimit(1).foregroundStyle(.secondary) }
                }
                Spacer()
                if let exitCode, exitCode != 0 { Text("Exit \(exitCode)").font(.caption).foregroundStyle(.red) }
                let count = text.split(separator:"\n",omittingEmptySubsequences:false).count - (text.hasSuffix("\n") ? 1 : 0)
                Text(count == 1 ? "1 line" : "\(count) lines").font(.caption).foregroundStyle(.secondary)
            }
        }.disclosureGroupStyle(TranscriptDisclosure(id:title == "Shell output" ? "shell-output" : "code-output"))
         .padding(.horizontal,12).padding(.vertical,3)
         .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:12))
    }
}

private struct TranscriptDisclosure:DisclosureGroupStyle {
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
                }.frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier(id)
             .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded { configuration.content.padding(.bottom,8) }
        }
    }
}

private struct OutputText: View {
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
                ScrollView([.horizontal,.vertical]) {
                    Text(verbatim:String(preview)).font(.system(.callout,design:.monospaced)).fixedSize().textSelection(.enabled)
                }.frame(height:min(260,CGFloat(max(1,rows))*lineHeight+4)).frame(maxWidth:.infinity,alignment:.leading)
                if preview.endIndex != text.endIndex { Button("Show more output") { limit += 12000 }.font(.caption) }
            }
        }
    }
}
