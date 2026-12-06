import SwiftUI

struct PiSettingsView: View {
    @ObservedObject var book:Notebook
    @Environment(\.dismiss) private var dismiss
    @State private var original = PiSettingsFile.Values()
    @State private var changes = PiSettingsFile.Values()
    @State private var loadError:String?
    @State private var saveError:String?
    @State private var saving = false
    @State private var confirmDiscard = false
    @State private var loaded = false
    @State private var showModels = false
    @State private var showBackground = false
    @State private var searchSettingsDirty = false
    @State private var duringTurn = UserDefaults.standard.string(forKey:"duringTurn") ?? "steer"
    @State private var initialDuringTurn = UserDefaults.standard.string(forKey:"duringTurn") ?? "steer"
    private var modified:Bool { !changes.isEmpty || duringTurn != initialDuringTurn }

    var body: some View {
        NavigationStack {
            Form {
                if let loadError {
                    Section("Couldn't read Pi settings") {
                        Text(loadError)
                        Button("Retry",action:load)
                    }
                }
                Section {
                    Button { showModels = true } label: { Label("Models and providers",systemImage:"cpu") }
                    Button { showBackground = true } label: { Label("Background activity",systemImage:"moon") }
                    NavigationLink { SearchSettingsView(hasUnsavedChanges:$searchSettingsDirty) } label: { Label("Web search",systemImage:"magnifyingglass") }
                }
                Section {
                    Picker("Send during a turn",selection:$duringTurn) {
                        Text("Steer Pi").tag("steer"); Text("Queue a follow-up").tag("followUp")
                    }
                    Picker("Steering messages",selection:value("steeringMode","one-at-a-time")) {
                        Text("One at a time").tag("one-at-a-time"); Text("All together").tag("all")
                    }
                    Picker("Follow-up messages",selection:value("followUpMode","one-at-a-time")) {
                        Text("One at a time").tag("one-at-a-time"); Text("All together").tag("all")
                    }
                    Toggle("Show skill commands",isOn:value("enableSkillCommands",true))
                } header: { Text("Conversation") } footer: { Text("Steering messages guide Pi during a turn. Follow-ups run after the turn finishes.") }
                 .disabled(!loaded)
                Section {
                    Toggle("Summarize long conversations",isOn:value("compaction.enabled",true))
                    if value("compaction.enabled",true).wrappedValue {
                        tokenPicker("Recent context","compaction.keepRecentTokens",20000)
                        tokenPicker("Reserved space","compaction.reserveTokens",16384)
                    }
                } header: { Text("Context") } footer: { Text("Pi keeps recent messages and summarizes older ones to leave room for the next response.") }
                 .disabled(!loaded)
                Section {
                    Toggle("Retry temporary errors",isOn:value("retry.enabled",true)).accessibilityIdentifier("retry-enabled")
                    if value("retry.enabled",true).wrappedValue {
                        let limit = value("retry.maxRetries",3)
                        Stepper("Maximum retries · \(limit.wrappedValue)",value:limit,in:1...10)
                    }
                } header: { Text("Connection") }
                 .disabled(!loaded)
                Section {
                    Toggle("Block images in tool results",isOn:value("images.blockImages",false))
                    Toggle("Resize images inside Linux",isOn:value("images.autoResize",false))
                } header: { Text("Images") } footer: { Text("PocketPi prepares attached photos on device. Additional resizing asks Pi to process images again inside Linux, including images read by tools.") }
                 .disabled(!loaded)
            }.disabled(saving)
             .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
             .toolbar {
                 ToolbarItem(placement:.cancellationAction) {
                     Button(modified ? "Cancel" : "Done") {
                         if modified { confirmDiscard = true } else { dismiss() }
                     }.disabled(saving)
                      .alert("Discard your settings changes?",isPresented:$confirmDiscard) {
                          Button("Discard changes",role:.destructive) { dismiss() }
                          Button("Keep editing",role:.cancel) {}
                      }
                 }
                 if modified {
                     ToolbarItem(placement:.confirmationAction) {
                         if saving { ProgressView().accessibilityLabel("Saving settings") }
                         else {
                             Button("Save",action:save)
                                 .disabled(!changes.isEmpty && (!loaded || !book.canConfigure || book.shellRunning || book.busy || book.changingSession))
                         }
                     }
                 }
             }
             .alert("Couldn’t save settings",isPresented:Binding(get:{ saveError != nil },set:{ if !$0 { saveError = nil } })) {
                 Button("OK",role:.cancel) {}
             } message: { Text(saveError ?? "") }
             .onAppear { if !loaded { load() } }
             .sheet(isPresented:$showModels) { ModelsView(book:book) }
             .sheet(isPresented:$showBackground) { BackgroundSettings(activity:book.background) }
        }
        .interactiveDismissDisabled(modified || saving || searchSettingsDirty)
    }
    private func load() {
        do {
            original = try book.settings.read()
            loadError = nil
            loaded = true
        } catch {
            loadError = error.localizedDescription
        }
    }
    private func save() {
        saving = true
        book.applySettings(changes,duringTurn:duringTurn) { result in
            saving = false
            switch result {
            case .success: dismiss()
            case .failure(let error): saveError = error.localizedDescription
            }
        }
    }
    private func value<T:Equatable>(_ key:String,_ fallback:T) -> Binding<T> {
        let initial = PiSettingsFile.value(key,in:original) as? T ?? fallback
        return Binding(get:{ changes[key] as? T ?? initial },set:{ newValue in
            if newValue == initial { changes.removeValue(forKey:key) } else { changes[key] = newValue }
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
