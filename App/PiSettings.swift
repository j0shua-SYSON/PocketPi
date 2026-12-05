import SwiftUI

struct PiSettingsFile {
    let url:URL
    typealias Values = [String:Any]

    func read() throws -> Values {
        guard FileManager.default.fileExists(atPath:url.path) else { return [:] }
        guard let value = try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? Values else {
            throw PocketError("Pi’s settings file could not be read.")
        }
        return value
    }
    static func value(_ path:String,in root:Values) -> Any? {
        let parts = path.split(separator:".",maxSplits:1).map(String.init)
        if parts.count == 2 { return (root[parts[0]] as? Values)?[parts[1]] }
        return root[path]
    }
    func apply(_ changes:Values) throws {
        var root = try read()
        for (path,value) in changes {
            let parts = path.split(separator:".",maxSplits:1).map(String.init)
            if parts.count == 2 {
                if root[parts[0]] != nil && !(root[parts[0]] is Values) { throw PocketError("Check the existing Pi setting for " + parts[0] + ".") }
                var section = root[parts[0]] as? Values ?? [:]
                section[parts[1]] = value
                root[parts[0]] = section
            } else { root[path] = value }
        }
        try JSONSerialization.data(withJSONObject:root,options:[.prettyPrinted,.sortedKeys]).write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }
}

struct PiSettingsView: View {
    @ObservedObject var book:Notebook
    @Environment(\.dismiss) private var dismiss
    @State private var original = PiSettingsFile.Values()
    @State private var changes = PiSettingsFile.Values()
    @State private var error = ""
    @State private var loaded = false
    @State private var showModels = false
    @State private var showBackground = false
    @State private var duringTurn = UserDefaults.standard.string(forKey:"duringTurn") ?? "steer"
    @State private var initialDuringTurn = UserDefaults.standard.string(forKey:"duringTurn") ?? "steer"
    private var modified:Bool { !changes.isEmpty || duringTurn != initialDuringTurn }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { showModels = true } label: { Label("Models and providers",systemImage:"cpu") }
                    Button { showBackground = true } label: { Label("Background activity",systemImage:"moon") }
                    NavigationLink { SearchSettingsView() } label: { Label("Web search",systemImage:"magnifyingglass") }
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
                Section {
                    Toggle("Summarize long conversations",isOn:value("compaction.enabled",true))
                    if value("compaction.enabled",true).wrappedValue {
                        tokenPicker("Recent context","compaction.keepRecentTokens",20000)
                        tokenPicker("Reserved space","compaction.reserveTokens",16384)
                    }
                } header: { Text("Context") } footer: { Text("Pi keeps recent messages and summarizes older ones to leave room for the next response.") }
                Section {
                    Toggle("Retry temporary errors",isOn:value("retry.enabled",true)).accessibilityIdentifier("retry-enabled")
                    if value("retry.enabled",true).wrappedValue {
                        let limit = value("retry.maxRetries",3)
                        Stepper("Maximum retries · \(limit.wrappedValue)",value:limit,in:1...10)
                    }
                } header: { Text("Connection") }
                Section {
                    Toggle("Block images in tool results",isOn:value("images.blockImages",false))
                    Toggle("Resize images inside Linux",isOn:value("images.autoResize",false))
                } header: { Text("Images") } footer: { Text("PocketPi prepares attached photos on device. Additional resizing asks Pi to process images again inside Linux, including images read by tools.") }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }.navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
             .toolbar {
                 ToolbarItem(placement:.cancellationAction) { Button(modified ? "Cancel" : "Done") { dismiss() } }
                 if modified {
                     ToolbarItem(placement:.confirmationAction) {
                         Button("Save") {
                             UserDefaults.standard.set(duringTurn,forKey:"duringTurn")
                             if !changes.isEmpty { book.applySettings(changes) }
                             dismiss()
                         }.disabled(!changes.isEmpty && (!loaded || !book.canConfigure || book.shellRunning || book.busy))
                     }
                 }
             }
             .onAppear {
                 if !loaded {
                     do { original = try book.settings.read(); loaded = true } catch { self.error = error.localizedDescription }
                 }
             }
             .sheet(isPresented:$showModels) { ModelsView(book:book) }
             .sheet(isPresented:$showBackground) { BackgroundSettings(activity:book.background) }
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
