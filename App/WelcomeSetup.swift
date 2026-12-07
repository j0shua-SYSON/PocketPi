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
                        // The same serif hero as the empty chat, so the two welcome screens read as one.
                        Text(started ? "Set Up Pi" : "Welcome to PocketPi")
                            .font(.system(.largeTitle,design:.serif,weight:.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(started ? "Choose a model provider. You can change these settings any time." : "Pi runs on your iPhone or iPad: your terminal, project files and chats live here. Pi can run commands and edit files, and it sends your prompts and attachments to the model provider you choose.")
                            .font(.body).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    if started {
                        VStack(spacing:12) {
                            entry(connected ? "Manage Providers" : "Connect a Provider",detail:"Sign in with a supported account, use an API key or connect a model server.",icon:connected ? "checkmark.circle.fill" : "key",action:{ providers = true })
                            entry("Customize Pi",detail:"Choose tool permissions, memory and preferences.",icon:"slider.horizontal.3",action:{ settings = true })
                        }
                    }
                    Button(started ? "Open PocketPi" : "Get Started") {
                        if started { finish() }
                        else { withAnimation(.pocketLayout(reduceMotion)) { started = true } }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                        .accessibilityIdentifier("welcome-continue")
                    if !started {
                        Button("Restore a Backup…") { restore = true }.frame(minHeight:44)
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
                NavigationStack { BackupSettings().toolbar { ToolbarItem(placement:.confirmationAction) { SheetClose { restore = false } } } }
            }
        }.interactiveDismissDisabled()
    }
    private func entry(_ title:LocalizedStringKey,detail:LocalizedStringKey,icon:String,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack(spacing:16) {
                Image(systemName:icon).font(.title2).foregroundStyle(.tint).frame(width:32).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:4) {
                    Text(title).font(.headline).foregroundStyle(Color.primary)
                    Text(detail).font(.subheadline).foregroundStyle(Color.secondary)
                }
                Spacer(minLength:8)
                Image(systemName:"chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Color(uiColor:.tertiaryLabel)).accessibilityHidden(true)
            }.padding().frame(maxWidth:.infinity,alignment:.leading)
             .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:PocketCorner.control+6,style:.continuous))
             .contentShape(RoundedRectangle(cornerRadius:PocketCorner.control+6,style:.continuous))
        }.buttonStyle(PocketPress())
    }
}
