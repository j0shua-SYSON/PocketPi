import SwiftUI

struct ToolActivity:View {
    let steps:[ToolCall]
    let working:Bool
    @Binding var expanded:Bool
    var openFile:((String) -> Void)?
    var memory:DisclosureMemory?
    var revealingMatch = false
    let openLink:(URL) -> Void

    var body:some View {
        DisclosureGroup(isExpanded:$expanded) {
            if expanded {
                LazyVStack(alignment:.leading,spacing:0) {
                    if steps.isEmpty {
                        Text("Waiting for Pi…").font(.subheadline).foregroundStyle(.secondary).padding(.vertical,6)
                    }
                    ForEach(steps.indices,id:\.self) { index in
                        ToolStep(tool:steps[index],last:index == steps.count-1,working:working,openFile:openFile,stored:memory?.binding("step." + (steps[index].id ?? String(index))),openLink:openLink)
                            .id((revealingMatch ? "found-step." : "step.") + String(index))
                    }
                }.padding(.leading,6)
            }
        } label: {
            ActivityLabel(working:working,count:steps.count,action:steps.last.map { $0.summary.isEmpty ? $0.label : $0.label + " · " + $0.summary },
                          failures:steps.filter(\.failed).count,lastFailed:steps.last?.failed == true)
        }.disclosureGroupStyle(TranscriptDisclosure(id:"tool-" + (steps.first?.name ?? "pending")))
    }
}

private struct ActivityLabel:View {
    let working:Bool
    let count:Int
    let action:String?
    let failures:Int
    let lastFailed:Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweeping = false
    private var failureDescription:String {
        let errors = failures == 1 ? String(localized:"1 failed step") : String(localized:"\(failures) failed steps")
        return lastFailed ? errors : errors + ". " + String(localized:"Last step succeeded")
    }
    private var title:String {
        if working { return String(localized:"Working…") }
        if count == 1 { return action ?? String(localized:"1 step") }
        let total = String(localized:"\(count) steps")
        return failures == 0 ? total : total + " · " + String(localized:"\(failures) failed")
    }
    var body:some View {
        HStack(spacing:PocketSpacing.small) {
            if working && reduceMotion { ProgressView().controlSize(.mini).accessibilityHidden(true) }
            if failures > 0 && !working {
                Image(systemName:"exclamationmark.circle.fill").font(.subheadline)
                    .foregroundStyle(lastFailed ? Color.red : Color.orange).accessibilityHidden(true)
            }
            Text(verbatim:title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).contentTransition(.opacity)
                .overlay {
                    if working && !reduceMotion {
                        GeometryReader { bounds in
                            LinearGradient(colors:[.clear,.primary.opacity(0.85),.clear],startPoint:.leading,endPoint:.trailing)
                                .frame(width:bounds.size.width*0.7)
                                .offset(x:bounds.size.width*(sweeping ? 1 : -0.7))
                        }.mask(Text(verbatim:title).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle))
                         // Scoped to the highlight: a repeating withAnimation in onAppear also animated the row's own
                         // position, so the label drifted whenever the transcript moved.
                         .animation(.linear(duration:1.8).repeatForever(autoreverses:false),value:sweeping)
                         .allowsHitTesting(false).accessibilityHidden(true)
                         .onAppear { sweeping = true }
                         .onDisappear { sweeping = false }
                    }
                }
        }.accessibilityElement(children:.ignore).accessibilityLabel(working ? (action ?? "Working") : title)
         .accessibilityValue(failures == 0 ? "" : failureDescription)
    }

}

private struct ToolStep:View {
    let tool:ToolCall
    @ScaledMetric(relativeTo:.subheadline) private var dotOffset:CGFloat = 18
    let last:Bool
    let working:Bool
    let openFile:((String) -> Void)?
    let stored:Binding<Bool>?
    let openLink:(URL) -> Void
    @State private var local = false
    private var expanded:Bool { stored?.wrappedValue ?? local }
    var body:some View {
        HStack(alignment:.top,spacing:PocketSpacing.control) {
            VStack(spacing:PocketSpacing.tight) {
                Circle().fill(.tertiary).frame(width:6,height:6).padding(.top,dotOffset)
                if !last { Rectangle().fill(.quaternary).frame(width:1).frame(maxHeight:.infinity) }
            }.frame(width:8).accessibilityHidden(true)
            DisclosureGroup(isExpanded:stored ?? $local) {
                if expanded { ToolDetails(tool:tool,working:working,openFile:openFile,openLink:openLink) }
            } label: {
                Text(verbatim:tool.summary.isEmpty ? tool.label : tool.label + " · " + tool.summary).font(.subheadline)
                    .foregroundStyle(.secondary).multilineTextAlignment(.leading).lineLimit(expanded ? nil : 2)
                if tool.failed { Image(systemName:"exclamationmark.circle.fill").font(.subheadline).foregroundStyle(.red).accessibilityLabel("Failed") }
            }.disclosureGroupStyle(TranscriptDisclosure(id:"activity-step-" + (tool.id ?? tool.name)))
        }
    }
}

private struct ToolDetails:View {
    let tool:ToolCall
    let working:Bool
    let openFile:((String) -> Void)?
    let openLink:(URL) -> Void
    @State private var fullOutput:String?
    var body:some View {
        VStack(alignment:.leading,spacing:PocketSpacing.small) {
            if let path = tool.arguments["path"] as? String, let openFile { Button(path,systemImage:"doc") { openFile(path) } }
            if tool.name != "web_search", !tool.arguments.isEmpty {
                if tool.name == "bash", let command = tool.arguments["command"] as? String {
                    OutputText(label:"Command",text:command)
                } else if tool.name == "write", let body = tool.arguments["content"] as? String {
                    OutputText(label:tool.arguments["path"] as? String ?? "File",text:body)
                } else if tool.name == "edit" {
                    let edits = tool.arguments["edits"] as? [[String:Any]] ?? [tool.arguments]
                    ForEach(edits.indices,id:\.self) { index in
                        if let old = edits[index]["oldText"] as? String { OutputText(label:"Removed",text:old) }
                        if let new = edits[index]["newText"] as? String { OutputText(label:"Added",text:new) }
                    }
                } else if let text = tool.argumentText {
                    OutputText(label:"Arguments",text:text)
                }
            }
            ForEach(tool.photos.indices,id:\.self) { ChatPhoto(data:tool.photos[$0]) }
            if let note = tool.note, !note.isEmpty {
                Text(verbatim:note).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(8)
            }
            // Live output only until the result arrives; afterwards the result box shows it once.
            if tool.result == nil, let progress = tool.progress { OutputText(label:String(localized:"Output"),text:progress) }
            if let code = tool.exitCode { Text("Exit status \(code)").font(.caption).foregroundStyle(.secondary) }
            if let result = tool.result {
                if let page = tool.searchPage {
                    Text(page.provider).font(.caption).foregroundStyle(.secondary)
                    if page.results.isEmpty { Text("No results").font(.subheadline) }
                    ForEach(page.results) { hit in SourceButton(hit:hit,open:openLink) }
                } else {
                    OutputText(label:tool.failed ? "Error" : "Result",text:fullOutput ?? result)
                    if let url = tool.outputFile,fullOutput == nil {
                        Button("Load Complete Output") { Task { fullOutput = await Task.detached { try? String(contentsOf:url,encoding:.utf8) }.value } }
                    }
                }
            } else if tool.progress == nil { Text(working ? "Running…" : "No result was recorded").font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical,5)
    }
}
