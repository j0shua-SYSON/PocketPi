import SwiftUI

struct LiveCanvas: View {
    let book: Notebook
    let visible: Bool
    let chat: () -> Void
    @StateObject private var watch = CanvasWatch()
    @State private var refresh = 0
    @State private var inspecting = false
    @State private var fullscreen = false
    @State private var pending: CanvasEvent?
    @State private var issue: String?
    @Environment(\.scenePhase) private var phase
    private var directory: URL? { visible && phase == .active ? book.canvasDirectory : nil }
    var body: some View {
        surface.navigationTitle("Canvas")
            .toolbar { ToolbarItemGroup(placement:.primaryAction) {
                Button("Return to chat",systemImage:"bubble.left.and.bubble.right",action:chat)
                Menu {
                    Button("Reload",systemImage:"arrow.clockwise") { refresh &+= 1; issue = nil; watch.start(directory) }
                    Button("Inspect Source",systemImage:"chevron.left.forwardslash.chevron.right") { inspecting = true }.disabled(watch.paths.isEmpty)
                    Button("Full Screen",systemImage:"arrow.up.left.and.arrow.down.right") { fullscreen = true }
                } label: { Label("Canvas options",systemImage:"ellipsis.circle") }
            } }
            .onChange(of:directory,initial:true) { _,url in pending = nil; issue = nil; watch.start(url) }
            .onChange(of:book.composerID) { pending = nil }
            .onDisappear { if !fullscreen { watch.stop() } }
            .onAppear { watch.start(directory) }
            .fullScreenCover(isPresented:$fullscreen) {
                NavigationStack { panel.navigationTitle("Canvas").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { fullscreen = false } } } }
            }
            .sheet(isPresented:$inspecting) { if let directory { CanvasSource(directory:directory,paths:watch.paths) } }
    }
    @ViewBuilder private var surface: some View {
        if fullscreen { Color.clear } else { panel }
    }
    private var panel: some View {
        VStack(spacing:0) {
            if let directory, watch.paths.contains("index.html") {
                CanvasWebView(directory:directory,revision:watch.revision &+ refresh,session:book.composerID,folder:book.currentFolder,receive:{ if pending == nil { pending = $0 } },failure:{ issue = $0 })
                    .id(directory)
            } else {
                ContentUnavailableView("Your canvas",systemImage:"rectangle.on.rectangle",description:Text("Ask Pi to build a chart, form or interactive page. The preview updates as Pi edits your workspace."))
                Button("Go to Chat",action:{ fullscreen = false; chat() }).buttonStyle(.borderedProminent)
            }
            if let issue { Text(issue).font(.footnote).foregroundStyle(.secondary).padding(8) }
            if let item = pending {
                Divider()
                VStack(alignment:.leading,spacing:8) {
                    Text(item.isPrompt ? "Follow-up from Canvas" : item.name).font(.headline)
                    ScrollView { Text(verbatim:item.payload).frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled) }.frame(maxHeight:110)
                    HStack {
                        Button("Dismiss") { pending = nil }
                        Spacer()
                        Button("Send to Pi") {
                            if book.sendCanvasEvent(item) { pending = nil; issue = nil }
                            else { issue = "This chat is unavailable. Reopen the original chat to continue." }
                        }.buttonStyle(.borderedProminent)
                    }
                }.padding().background(.bar)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}

private struct CanvasSource: View {
    let directory: URL
    let paths: [String]
    @State private var path = "index.html"
    @State private var source = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack {
                Picker("File",selection:$path) { ForEach(paths,id:\.self) { Text($0).tag($0) } }.pickerStyle(.menu)
                ScrollView([.horizontal,.vertical]) { Text(verbatim:source).font(.system(.footnote,design:.monospaced)).textSelection(.enabled).padding() }
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            }.navigationTitle("Canvas Source").toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { dismiss() } } }
                .task(id:path) {
                    let selected = path
                    let value = await Task.detached(priority:.userInitiated) {
                        do {
                            let data = try CanvasFiles(directory:directory).read(selected)
                            guard let text = String(data:data.prefix(256 * 1024),encoding:.utf8) else { return "This is a binary file." }
                            return text + (data.count > 256 * 1024 ? "\n… Source preview limited to 256 KiB." : "")
                        } catch { return error.localizedDescription }
                    }.value
                    if !Task.isCancelled { source = value }
                }
        }
    }
}
