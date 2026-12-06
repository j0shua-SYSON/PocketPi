import SwiftUI

struct ToolActivity:View {
    let steps:[ToolCall]
    let working:Bool
    @Binding var expanded:Bool
    let openLink:(URL) -> Void

    var body:some View {
        DisclosureGroup(isExpanded:$expanded) {
            if expanded {
                VStack(alignment:.leading,spacing:0) {
                    if steps.isEmpty {
                        Text("Waiting for Pi").font(.subheadline).foregroundStyle(.secondary).padding(.vertical,6)
                    }
                    ForEach(steps.indices,id:\.self) { index in
                        ToolStep(tool:steps[index],last:index == steps.count-1,working:working,openLink:openLink)
                    }
                }.padding(.leading,6)
            }
        } label: {
            ActivityLabel(working:working,failures:steps.filter(\.failed).count)
        }.disclosureGroupStyle(TranscriptDisclosure(id:"tool-" + (steps.first?.name ?? "pending")))
    }
}

private struct ActivityLabel:View {
    let working:Bool
    let failures:Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false
    private var title:String {
        if working { return "Working.." }
        if failures == 0 { return "Worked" }
        return failures == 1 ? "1 action failed" : "\(failures) actions failed"
    }
    private var label:some View { Text(verbatim:title).font(.subheadline.weight(.medium)) }

    var body:some View {
        label.foregroundStyle(.secondary)
            .overlay {
                if working && visible && !reduceMotion && scenePhase == .active {
                    TimelineView(.animation(minimumInterval:1.0/24.0)) { timeline in
                        GeometryReader { bounds in
                            let width = bounds.size.width
                            let fraction = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:1.8)/1.8
                            LinearGradient(colors:[.clear,.primary.opacity(0.88),.clear],startPoint:.leading,endPoint:.trailing)
                                .frame(width:width*0.75)
                                .offset(x:width*(fraction*1.75-0.75))
                        }
                    }.mask(label).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onAppear { visible = true }
            .onDisappear { visible = false }
    }
}

private struct ToolStep:View {
    let tool:ToolCall
    let last:Bool
    let working:Bool
    let openLink:(URL) -> Void
    @State private var expanded = false
    var body:some View {
        HStack(alignment:.top,spacing:12) {
            VStack(spacing:5) {
                Circle().fill(.tertiary).frame(width:6,height:6).padding(.top,19)
                if !last { Rectangle().fill(.quaternary).frame(width:1).frame(maxHeight:.infinity) }
            }.frame(width:8).accessibilityHidden(true)
            DisclosureGroup(isExpanded:$expanded) {
                if expanded { ToolDetails(tool:tool,working:working,openLink:openLink) }
            } label: {
                Text(verbatim:tool.note ?? (tool.summary.isEmpty ? tool.label : tool.summary)).font(.subheadline)
                    .foregroundStyle(.secondary).multilineTextAlignment(.leading).lineLimit(expanded ? nil : 2)
                if tool.failed { Image(systemName:"exclamationmark.circle").accessibilityLabel("Error") }
            }.disclosureGroupStyle(TranscriptDisclosure(id:"activity-step-" + (tool.id ?? tool.name)))
        }
    }
}

private struct ToolDetails:View {
    let tool:ToolCall
    let working:Bool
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
            if let code = tool.exitCode { Text("Exit status \(code)").font(.caption).foregroundStyle(.secondary) }
            if let result = tool.result {
                if let page = tool.searchPage {
                    Text(page.provider).font(.caption).foregroundStyle(.secondary)
                    if page.results.isEmpty { Text("No results").font(.subheadline) }
                    ForEach(page.results) { hit in SourceButton(hit:hit,open:openLink) }
                } else { OutputText(label:tool.failed ? "Error" : "Result",text:result) }
            } else { Text(working ? "Waiting for Pi" : "No result was recorded").font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical,5)
    }
}
