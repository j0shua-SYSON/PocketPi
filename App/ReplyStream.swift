import SwiftUI

// Publish complete paragraphs separately from the unfinished tail. The display updates
// at most 25 times per second while every delta remains in the buffer.
@MainActor @Observable final class ReplyStream {
    private(set) var finished: [String] = []
    private(set) var tail = ""
    private(set) var hasText = false
    private(set) var revision = 0
    @ObservationIgnored private var pending = ""
    @ObservationIgnored private var scheduled: Task<Void,Never>?
    @ObservationIgnored private var fence: Character?
    @ObservationIgnored private var scanned = 0
    @ObservationIgnored private var lastBlock: Int?
    func append(_ text:String,index:Int?) {
        if let index, let lastBlock, index != lastBlock { pending += "\n\n" }
        if let index { lastBlock = index }
        pending += text
        if scheduled == nil {
            scheduled = Task { [weak self] in
                try? await Task.sleep(for:.milliseconds(40))
                guard !Task.isCancelled else { return }; self?.flush()
            }
        }
    }
    private func flush() {
        scheduled = nil
        guard !pending.isEmpty else { return }
        var buffer = tail + pending; pending = ""
        let ns = buffer as NSString
        var cursor = scanned, boundary = 0
        while cursor < ns.length {
            let newline = ns.range(of:"\n",options:[],range:NSRange(location:cursor,length:ns.length-cursor))
            guard newline.location != NSNotFound else { break }
            let line = ns.substring(with:NSRange(location:cursor,length:newline.location-cursor)).trimmingCharacters(in:.whitespaces)
            if line.hasPrefix("~~~") || line.hasPrefix("```") {
                if fence == line.first { fence = nil } else if fence == nil { fence = line.first }
            }
            cursor = NSMaxRange(newline)
            if fence == nil && line.isEmpty {
                let part = ns.substring(with:NSRange(location:boundary,length:cursor-boundary))
                if !part.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { finished.append(part) }
                boundary = cursor
            }
        }
        if boundary > 0 { buffer = ns.substring(from:boundary) }
        scanned = cursor - boundary
        tail = buffer; hasText = true; revision &+= 1
    }
    func reset() {
        scheduled?.cancel(); scheduled = nil; pending = ""; tail = ""; finished = []
        hasText = false; fence = nil; scanned = 0; lastBlock = nil
    }
}
struct StreamingRow: View {
    let stream: ReplyStream
    let onSelection: () -> Void
    let open: (URL)->Void
    private var previewTail:String {
        let text = stream.tail
        if text.contains("~~~") || text.contains("```") { return text }
        let last = text.split(separator:"\n",omittingEmptySubsequences:false).last ?? ""
        if last == "#" || last == "-" || last == "*" { return String(text.dropLast()) }
        for mark in ["**","__","`"] {
            let parts = last.components(separatedBy:mark)
            if parts.count.isMultiple(of:2),parts.first?.hasSuffix("\\") != true { return text + mark }
        }
        return text
    }
    var body: some View {
        VStack(alignment:.leading,spacing:PocketSpacing.small) {
            ForEach(stream.finished.indices,id:\.self) { i in
                AssistantText(source:stream.finished[i],onSelection:onSelection,openLink:open)
            }
            if !stream.tail.isEmpty { AssistantText(source:previewTail,onSelection:onSelection,openLink:open) }
        }
    }
}

struct ObservedPanel<Content:View>: View {
    @ViewBuilder let content: () -> Content
    var body:some View { content() }
}

@MainActor @Observable final class DisclosureMemory {
    private var states: [String:Bool] = [:]
    func binding(_ key:String, initial:Bool = false) -> Binding<Bool> {
        Binding(get:{ self.states[key] ?? initial },set:{ self.states[key] = $0 })
    }
    func reset() { states.removeAll() }
}

/// Live reasoning streams token by token; reading it here keeps those updates out of the transcript rows.
struct LiveReasoningRow:View {
    let book:Notebook
    @Binding var expanded:Bool
    var body:some View {
        if !book.liveThinking.isEmpty {
            DisclosureGroup(isExpanded:$expanded) {
                Text(verbatim:book.liveThinking).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            } label: {
                Text("Thinking…").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            }.disclosureGroupStyle(TranscriptDisclosure(id:"live-reasoning"))
        }
    }
}
