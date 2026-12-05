import SwiftUI

struct ToolActivity:View {
    let steps:[ToolCall]
    let openLink:(URL) -> Void
    @State private var expanded = false

    private var title:String {
        guard let first = steps.first else { return "Tool activity" }
        let running = steps.contains { $0.result == nil }
        switch first.activity {
        case "search": return running ? "Searching the web…" : "Searched the web"
        case "command": return running ? "Running commands…" : (steps.count == 1 ? "Ran command" : "Ran \(steps.count) commands")
        case "browser": return running ? "Using the browser…" : (steps.count == 1 ? "Used the browser" : "Took \(steps.count) browser actions")
        case "files":
            if steps.count == 1 {
                switch first.name {
                case "read": return running ? "Reading file…" : "Read file"
                case "write": return running ? "Writing file…" : "Wrote file"
                case "edit": return running ? "Editing file…" : "Edited file"
                default: return running ? "Searching files…" : "Searched files"
                }
            }
            return running ? "Working with files…" : "File activity · \(steps.count) steps"
        default: return steps.count == 1 ? first.label : first.label + " · \(steps.count) steps"
        }
    }
    var body:some View {
        DisclosureGroup(isExpanded:$expanded) {
            if expanded {
                VStack(alignment:.leading,spacing:0) {
                    ForEach(steps.indices,id:\.self) { index in
                        let tool = steps[index]
                        if let note = tool.note { Text(verbatim:note).font(.subheadline).foregroundStyle(.secondary).padding(.vertical,5) }
                        if steps.count == 1 && tool.name != "web_search" {
                            ToolDetails(tool:tool,openLink:openLink)
                        } else {
                            ToolStep(tool:tool,last:index == steps.count-1,openLink:openLink)
                        }
                    }
                }.padding(.leading,8)
            }
        } label: {
            HStack(spacing:6) {
                Text(title).font(.subheadline.weight(.medium))
                if steps.contains(where:{ $0.failed }) { Image(systemName:"exclamationmark.circle").accessibilityLabel("Error") }
            }.foregroundStyle(.secondary)
        }.disclosureGroupStyle(TranscriptDisclosure(id:"tool-" + (steps.first?.name ?? "activity")))
    }
}

private struct ToolStep:View {
    let tool:ToolCall
    let last:Bool
    let openLink:(URL) -> Void
    @State private var expanded = false
    var body:some View {
        HStack(alignment:.top,spacing:12) {
            VStack(spacing:5) {
                Circle().fill(.tertiary).frame(width:6,height:6).padding(.top,19)
                if !last { Rectangle().fill(.quaternary).frame(width:1).frame(maxHeight:.infinity) }
            }.frame(width:8).accessibilityHidden(true)
            DisclosureGroup(isExpanded:$expanded) {
                if expanded { ToolDetails(tool:tool,openLink:openLink) }
            } label: {
                Text(verbatim:tool.summary.isEmpty ? tool.label : tool.summary).font(.subheadline)
                    .foregroundStyle(.secondary).multilineTextAlignment(.leading).lineLimit(expanded ? nil : 2)
                if tool.failed { Image(systemName:"exclamationmark.circle").accessibilityLabel("Error") }
            }.disclosureGroupStyle(TranscriptDisclosure(id:"activity-step-" + (tool.id ?? tool.name)))
        }
    }
}

private struct ToolDetails:View {
    let tool:ToolCall
    let openLink:(URL) -> Void
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            if tool.name != "web_search", !tool.arguments.isEmpty {
                if tool.name == "bash", let command = tool.arguments["command"] as? String {
                    OutputText(label:"Command",text:command)
                } else if JSONSerialization.isValidJSONObject(tool.arguments),
                          let bytes = try? JSONSerialization.data(withJSONObject:tool.arguments,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) {
                    OutputText(label:"Arguments",text:String(decoding:bytes,as:UTF8.self))
                }
            }
            if let result = tool.result {
                if tool.name == "web_search", !tool.failed, let page = try? JSONDecoder().decode(WebSearch.Page.self,from:Data(result.utf8)) {
                    Text(page.provider).font(.caption).foregroundStyle(.secondary)
                    if page.results.isEmpty { Text("No results").font(.subheadline) }
                    ForEach(page.results) { hit in
                        if let link = URL(string:hit.url) {
                            Button { openLink(link) } label: {
                                VStack(alignment:.leading,spacing:3) {
                                    Text(hit.title).font(.subheadline.weight(.semibold))
                                    Text(link.host ?? hit.url).font(.caption).foregroundStyle(.secondary)
                                    if !hit.snippet.isEmpty { Text(hit.snippet).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
                                }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityHint("Opens in PocketPi’s browser")
                        }
                    }
                } else { OutputText(label:tool.failed ? "Error" : "Result",text:result) }
            } else { ProgressView().controlSize(.small).accessibilityLabel("Waiting for Pi") }
        }.padding(.vertical,5)
    }
}
