import SwiftUI

/// The launch guide and Settings share the real provider, download and permission flows.
struct WelcomeSetup: View {
    let book: Notebook
    var firstLaunch = false
    let finish: () -> Void

    @AppStorage("welcomeChoosingModel") private var resumeSetup = false
    @State private var started = false
    @State private var providers = false
    @State private var permissions = false
    @State private var restore = false
    @State private var local = false
    @State private var controls = AgentControls.load()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @AccessibilityFocusState private var headerFocused:Bool

    private var library:LocalLibrary { .shared }
    private var remote:[String] { book.configuredProviders.filter { $0 != LocalModel.provider } }
    private var connected:Bool { !book.configuredProviders.isEmpty }
    private var choosing:Bool { firstLaunch ? resumeSetup : started }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let split = WorkspaceLayout.columns(width:geometry.size.width,height:geometry.size.height,
                                                    minimum:830,largeText:textSize.isAccessibilitySize)
                ScrollView {
                    let layout = split ? AnyLayout(HStackLayout(alignment:.center,spacing:52))
                                       : AnyLayout(VStackLayout(alignment:.leading,spacing:28))
                    layout {
                        introduction
                            .frame(maxWidth:split ? 350 : .infinity,alignment:.leading)
                        VStack(alignment:.leading,spacing:20) {
                            if choosing { setup } else { overview }
                            actions
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                    .padding(.horizontal,split ? 42 : 24).padding(.vertical,28)
                    .frame(maxWidth:split ? 1000 : 540)
                    .frame(maxWidth:.infinity,minHeight:geometry.size.height)
                }.scrollBounceBehavior(.basedOnSize)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if choosing {
                    ToolbarItem(placement:.topBarLeading) {
                        Button("Back",systemImage:"chevron.backward") { advance(false) }
                    }
                }
                ToolbarItem(placement:.topBarTrailing) {
                    Button(firstLaunch && !connected ? "Set Up Later" : "Close",action:complete)
                        .accessibilityIdentifier("welcome-close")
                }
            }
            .sheet(isPresented:$providers,onDismiss:{ book.applyProviderChanges() }) {
                ProviderManagement(book:book) { _ in providers = false }
            }
            .workspaceSheet(isPresented:$local) { LocalModelLibrary(book:book) }
            .sheet(isPresented:$permissions) {
                NavigationStack {
                    PermissionSettings(controls:$controls)
                        .toolbar { ToolbarItem(placement:.confirmationAction) { SheetClose { permissions = false } } }
                }
            }
            .sheet(isPresented:$restore) {
                NavigationStack { BackupSettings().toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { restore = false } } } }
            }
        }.interactiveDismissDisabled()
    }

    private var introduction:some View {
        VStack(alignment:.leading,spacing:18) {
            Image("LaunchMark").resizable().scaledToFit().frame(width:70,height:70)
                .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:10) {
                Text(choosing ? "Set up your workspace" : "Welcome to PocketPi")
                    .font(.system(.largeTitle,design:.serif,weight:.semibold))
                    .accessibilityAddTraits(.isHeader).accessibilityFocused($headerFocused)
                Text(choosing
                     ? "Choose where Pi runs your prompts, then review what it can do. You can change both in Settings."
                     : "A coding workspace with Pi, a Linux terminal and a browser. Your files and chats live on this device.")
                    .font(.body).foregroundStyle(.secondary)
            }.fixedSize(horizontal:false,vertical:true)
            if choosing && connected {
                Label(book.ready ? "Model setup complete" : "Model configured",systemImage:"checkmark.circle.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.tint)
            }
        }
    }

    private var overview:some View {
        VStack(alignment:.leading,spacing:22) {
            row("Work on a project",detail:"Start in PocketPi Files or connect a folder from the Files app.",icon:"folder")
            row("Choose your model",detail:"Use an account, an API key or a model server. On supported devices you can also download a model.",icon:"cpu")
            row("Review Pi’s work",detail:"Pi can run commands and edit files. Choose when it needs your approval and review changes in chat.",icon:"checklist")
        }
    }

    private var providerDetail:String {
        guard let first = remote.first else { return String(localized:"Sign in, enter an API key or connect a model server.") }
        let name = book.providers.name(first)
        return remote.count == 1 ? name : String(localized:"\(name) and \(remote.count - 1) more")
    }

    private var localDetail:String {
        if let item = library.downloading {
            return String(localized:"\(item.name) · \(library.progress.formatted(.percent))")
        }
        if let item = library.enabled.first { return String(localized:"Installed · \(item.title)") }
        if library.capacity.weightLimit == 0 { return String(localized:"Unavailable on this device") }
        return String(localized:"Browse models that fit this device. No API key required.")
    }

    private var setup:some View {
        VStack(alignment:.leading,spacing:12) {
            entry(remote.isEmpty ? "Connect a Provider" : "Manage Providers",detail:providerDetail,
                  icon:remote.isEmpty ? "key" : "checkmark.circle.fill") { providers = true }
                .accessibilityIdentifier("welcome-provider")
            if library.capacity.weightLimit > 0 || !library.installed.isEmpty {
                entry("On-Device Models",detail:localDetail,icon:"cpu") { local = true }
                    .accessibilityIdentifier("welcome-local")
            }
            entry("Permissions",detail:controls.level.title,icon:"hand.raised") { permissions = true }
                .accessibilityIdentifier("welcome-permissions")
            Text("Remote models receive prompts, attachments and tool results. On-device models process text here. Tools and extensions can still use the network.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }

    private var actions:some View {
        VStack(spacing:4) {
            Button {
                if choosing { complete() } else { advance(true) }
            } label: {
                Text(!choosing ? "Get Started" : connected ? "Open PocketPi" : "Explore Without a Model")
                    .font(.headline).multilineTextAlignment(.center)
                    .frame(maxWidth:.infinity,minHeight:28)
            }.buttonStyle(.borderedProminent).controlSize(.large)
                .accessibilityIdentifier("welcome-continue")
            Button("Restore a Backup…") { restore = true }.frame(minHeight:44)
        }
    }

    private func advance(_ next:Bool) {
        withAnimation(.pocketLayout(reduceMotion)) {
            if firstLaunch { resumeSetup = next } else { started = next }
        }
        headerFocused = true
    }

    private func complete() {
        if firstLaunch { resumeSetup = false }
        finish()
    }

    private func row(_ title:LocalizedStringKey,detail:LocalizedStringKey,icon:String) -> some View {
        HStack(alignment:.top,spacing:16) {
            Image(systemName:icon).font(.title2).foregroundStyle(.tint).frame(width:30).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.headline).foregroundStyle(Color.primary)
                Text(detail).font(.subheadline).foregroundStyle(Color.secondary)
            }.fixedSize(horizontal:false,vertical:true)
        }.accessibilityElement(children:.combine)
    }

    private func entry(_ title:LocalizedStringKey,detail:String,icon:String,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack(spacing:10) {
                row(title,detail:"\(detail)",icon:icon)
                Spacer(minLength:0)
                Image(systemName:"chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding().frame(maxWidth:.infinity,alignment:.leading)
            .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:PocketCorner.control+6,style:.continuous))
            .contentShape(Rectangle())
        }.buttonStyle(PocketPress())
    }
}
