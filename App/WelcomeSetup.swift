import SwiftUI

struct WelcomeSetup: View {
    let book: Notebook
    let finish: () -> Void
    @State private var started = false
    @State private var providers = false
    @State private var settings = false
    @State private var restore = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var connected: Bool { !book.configuredProviders.isEmpty }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:28) {
                    Image("LaunchMark").resizable().scaledToFit().frame(width:76,height:76)
                        .accessibilityHidden(true)
                    VStack(alignment:.leading,spacing:10) {
                        Text(started ? "Set up your workspace" : "Welcome to PocketPi")
                            .font(.system(.largeTitle,design:.rounded,weight:.bold))
                            .accessibilityAddTraits(.isHeader)
                        Text(started ? "Choose a model provider. You can change these settings any time." : "Bring Pi to your iPhone or iPad. Your terminal, project files and chats live here. Your chosen provider runs the model.")
                            .font(.body).foregroundStyle(.secondary)
                    }
                    if started {
                        VStack(spacing:12) {
                            entry(connected ? "Manage providers" : "Connect a provider",detail:"Sign in with a supported account, use an API key or connect a model server.",icon:connected ? "checkmark.circle.fill" : "key",action:{ providers = true })
                            entry("Customize Pi",detail:"Choose tool permissions, memory and preferences.",icon:"slider.horizontal.3",action:{ settings = true })
                        }
                    }
                    Button(started ? "Open PocketPi" : "Get Started") {
                        if started { finish() }
                        else { withAnimation(.pocketLayout(reduceMotion)) { started = true } }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                        .accessibilityIdentifier("welcome-continue")
                    if !started {
                        Button("Restore a workstation") { restore = true }
                    }
                }.frame(maxWidth:480,alignment:.leading)
                    .padding(.horizontal,28).padding(.vertical,42)
                    .frame(maxWidth:.infinity)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Set Up Later",action:finish) } }
            .sheet(isPresented:$providers,onDismiss:{ book.applyProviderChanges() }) {
                ProviderManagement(book:book) { _ in providers = false }
            }
            .sheet(isPresented:$settings) { PiSettingsView(book:book) }
            .sheet(isPresented:$restore) {
                NavigationStack { BackupSettings().toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { restore = false } } } }
            }
        }.interactiveDismissDisabled()
    }
    private func entry(_ title:String,detail:String,icon:String,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack(spacing:16) {
                Image(systemName:icon).font(.title2).foregroundStyle(.tint)
                VStack(alignment:.leading,spacing:4) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(); Image(systemName:"chevron.right").font(.caption).foregroundStyle(.tertiary)
            }.padding().frame(maxWidth:.infinity,alignment:.leading).background(.thinMaterial,in:RoundedRectangle(cornerRadius:18))
        }.buttonStyle(.plain)
    }
}
