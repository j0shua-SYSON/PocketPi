import SwiftUI

struct PiSettingsView: View {
    @Bindable var book:Notebook
    @Environment(\.dismiss) private var dismiss
    @State private var original = PiSettingsFile.Values()
    @State private var loadError:String?
    @State private var saveError:String?
    @State private var confirmReset = false
    @State private var welcome = false
    @AppStorage(Haptics.key) private var haptics = true
    @State private var loaded = false
    @State private var controls = AgentControls()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchSettingsDirty = false
    @AppStorage("duringTurn") private var duringTurn = "steer"
    @State private var path:[ProviderRoute] = []

    var body: some View {
        NavigationStack(path:$path) {
            Form {
                if let loadError {
                    Section {
                        IssueLabel(loadError)
                        Button("Try Again",action:load)
                        Button("Reset Pi Settings",role:.destructive) { confirmReset = true }
                            .disabled(book.busy)
                            .confirmationDialog("Reset Pi settings?",isPresented:$confirmReset,titleVisibility:.visible) {
                                Button("Reset Settings",role:.destructive) {
                                    do {
                                        _ = try book.settings.backup()
                                        try book.settings.apply(["images.autoResize":false,"npmCommand":["bun"]])
                                        load()
                                        // Restart through the settings state machine, so chat state stays consistent.
                                        book.settingsWereReset()
                                    } catch { saveError = error.localizedDescription }
                                }
                            } message: { Text("The current settings file will be backed up. Your chats and providers are kept.") }
                    }
                }
                Section("Pi") {
                    NavigationLink(value:ProviderRoute.providers) { Label("Providers",systemImage:"key") }
                    NavigationLink {
                        InstructionsEditor(directory:book.rpc.workspace.state,heading:String(localized:"Standing Instructions"),
                                           hint:String(localized:"Pi follows these instructions in every chat, in every folder."))
                    } label: { Label("Standing Instructions",systemImage:"text.badge.checkmark") }
                    NavigationLink { MemorySettings(directory:book.rpc.workspace.state) } label: { Label("Memory and Persona",systemImage:"brain.head.profile") }
                    NavigationLink { PackageGallery(book:book) } label: { Label("Packages",systemImage:"shippingbox") }
                    NavigationLink { SearchSettingsView(hasUnsavedChanges:$searchSettingsDirty) } label: { Label("Web Search",systemImage:"globe") }
                }
                Section("Access") {
                    NavigationLink { PermissionSettings(controls:$controls) } label: {
                        LabeledContent { Text(verbatim:controls.level.title) } label: { Label("Permissions",systemImage:"hand.raised") }
                    }.accessibilityIdentifier("permissions")
                    NavigationLink { SecretsView(book:book) } label: { Label("Secrets",systemImage:"key.horizontal") }
                    NavigationLink { DeviceBridgeSettings() } label: { Label("Device Files",systemImage:"folder.badge.gearshape") }
                }
                Section("Automation") {
                    NavigationLink { BackgroundSettings(activity:book.background) } label: { Label("Background Activity",systemImage:"hourglass") }
                    NavigationLink { NightShiftView(book:book) } label: { Label("Night Shift",systemImage:"moon.zzz") }
                    NavigationLink { PocketServerView(book:book) } label: { Label("Pocket Server",systemImage:"wifi") }
                }
                AppLockSettings()
                Section {
                    Picker("Messages During a Task",selection:$duringTurn) {
                        Text("Add to the Task").tag("steer"); Text("Send After the Task").tag("followUp")
                    }
                    Picker("Steering Messages",selection:value("steeringMode","one-at-a-time")) {
                        Text("One at a Time").tag("one-at-a-time"); Text("All Together").tag("all")
                    }
                    Picker("Follow-up Messages",selection:value("followUpMode","one-at-a-time")) {
                        Text("One at a Time").tag("one-at-a-time"); Text("All Together").tag("all")
                    }
                    Toggle("Show Skill Commands",isOn:value("enableSkillCommands",true))
                } header: { Text("Chat") } footer: { Text("Messages added to a task guide Pi while it works. Follow-ups wait until the task finishes.") }
                 .disabled(!loaded)
                Section {
                    Toggle("Summarize Long Chats",isOn:value("compaction.enabled",true))
                    if value("compaction.enabled",true).wrappedValue {
                        tokenPicker("Keep Recent Messages","compaction.keepRecentTokens",20000)
                        tokenPicker("Room for the Reply","compaction.reserveTokens",16384)
                    }
                } header: { Text("Context") } footer: { Text("Higher values keep more recent messages or leave more space for Pi’s next reply.") }
                 .disabled(!loaded)
                Section {
                    Toggle("Retry Temporary Errors",isOn:value("retry.enabled",true)).accessibilityIdentifier("retry-enabled")
                    if value("retry.enabled",true).wrappedValue {
                        let limit = value("retry.maxRetries",3)
                        Stepper(value:limit,in:1...10) { LabeledContent("Maximum Retries",value:limit.wrappedValue.formatted()) }
                    }
                } header: { Text("Connection") }
                 .disabled(!loaded)
                Section {
                    Toggle("Block Images Sent to the Model",isOn:value("images.blockImages",false))
                    Toggle("Resize Large Images",isOn:value("images.autoResize",false))
                } header: { Text("Images") } footer: { Text("Blocking images can prevent the model from seeing photos and tool results. Resizing in Pi also applies to images opened by tools.") }
                 .disabled(!loaded)
                Section("Data") {
                    NavigationLink { UsageView(book:book) } label: { Label("Usage",systemImage:"chart.bar") }.accessibilityIdentifier("usage")
                    NavigationLink { BackupSettings() } label: { Label("Backup and Restore",systemImage:"clock.arrow.circlepath") }
                    NavigationLink { StorageSettings(workspace:book.rpc.workspace,mayClearHistory:{ !book.busy && !book.changingSession }) } label: {
                        Label("Storage",systemImage:"internaldrive")
                    }
                    NavigationLink { PiSetupView(book:book) } label: { Label("Pi Setup on Other Computers",systemImage:"laptopcomputer") }
                }
                Section {
                    Toggle(isOn:$haptics) { Label("Haptics",systemImage:"iphone.radiowaves.left.and.right") }
                    Button { welcome = true } label: { Label("Setup Guide",systemImage:"sparkles") }
                    NavigationLink { PocketAbout() } label: { Label("About PocketPi",systemImage:"info.circle") }
                } header: { Text("General") } footer: {
                    // Pi restarts to apply some settings; the note sits under the last group, not in a section of its own.
                    VStack(alignment:.leading,spacing:PocketSpacing.small) {
                        Text("Haptics are the taps and vibrations when you send, when Pi finishes, and for other actions.")
                        if book.settingsNeedRestart {
                            Label(book.busy ? "Pi restarts to apply these settings when the current task finishes." : "Pi restarts to apply these settings when you close Settings.",systemImage:"arrow.clockwise.circle")
                        }
                    }
                }
            }.animation(.pocketLayout(reduceMotion),value:value("retry.enabled",true).wrappedValue)
             .animation(.pocketLayout(reduceMotion),value:value("compaction.enabled",true).wrappedValue)
             .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
             .navigationDestination(for:ProviderRoute.self) { route in SettingsProviderRoute(route:route,book:book,path:$path) }
             .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } } }
             .alert("Couldn’t save settings",isPresented:Binding(get:{ saveError != nil },set:{ if !$0 { saveError = nil } })) {
                 Button("OK",role:.cancel) {}
             } message: { Text(saveError ?? "") }
             .workspaceSheet(isPresented:$welcome,onDismiss:{ controls = AgentControls.load() }) { WelcomeSetup(book:book) { welcome = false } }
             .onAppear { if !loaded { load() } }
        }.onAppear { book.beginSettings() }.onDisappear { book.finishSettings(); book.applyProviderChanges() }
    }
    private func load() {
        do {
            original = try book.settings.effective()
            controls = AgentControls.load()
            loadError = nil
            loaded = true
        } catch {
            loadError = error.localizedDescription
        }
    }
    private func value<T:Equatable>(_ key:String,_ fallback:T) -> Binding<T> {
        Binding(get:{ PiSettingsFile.value(key,in:original) as? T ?? fallback },set:{ newValue in
            do {
                try book.setPreference(key,value:newValue)
                original = try book.settings.effective()
            } catch { saveError = error.localizedDescription }
        })
    }
    private func tokenPicker(_ title:String,_ key:String,_ fallback:Int) -> some View {
        let selected = value(key,fallback)
        return Picker(title,selection:selected) {
            ForEach(Array(Set([4096,8192,16384,20000,32768,selected.wrappedValue])).sorted(),id:\.self) { number in
                Text("\(number.formatted()) tokens").tag(number)
            }
        }
    }
}
