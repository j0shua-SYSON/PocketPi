import SwiftUI

/// Settings → Permissions: how much Pi may do without asking.
struct PermissionSettings: View {
    @Binding var controls: AgentControls
    @State private var problem: String?
    @State private var needsRepair = false

    var body: some View {
        Form {
            if needsRepair {
                Section {
                    Button("Reset Permissions to Read Only") {
                        do {
                            try AgentControls.repair()
                            controls = AgentControls.load()
                            needsRepair = AgentControls.needsRepair
                        } catch { problem = error.localizedDescription }
                    }
                } footer: {
                    Text("Saved permissions couldn’t be read. Resetting keeps a copy and pauses changes until you choose a new access level.")
                }
            }
            Section {
                ForEach([AgentControls.Level.full,.ask,.readOnly]) { level in
                    Button { save { $0.apply(level) } } label: {
                        HStack(alignment:.firstTextBaseline,spacing:PocketSpacing.control) {
                            Image(systemName:symbol(level)).foregroundStyle(.tint).frame(width:28)
                            VStack(alignment:.leading,spacing:2) {
                                Text(verbatim:level.title).foregroundStyle(Color.primary)
                                Text(verbatim:level.detail).font(.caption).foregroundStyle(Color.secondary)
                            }
                            Spacer(minLength:0)
                            if controls.level == level {
                                Image(systemName:"checkmark").fontWeight(.semibold).foregroundStyle(.tint).accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(controls.level == level ? .isSelected : [])
                    .accessibilityIdentifier("permission-level-" + level.rawValue)
                }
            } header: { Text("Pi’s Access") } footer: {
                Text(controls.level == .custom
                     ? "You’ve chosen each kind of action separately below."
                     : "Whatever you choose, PocketPi records the files Pi changes, so you can review and revert them from the chat.")
            }
            Section {
                policy("Shell Commands",symbol:"terminal",key:\.commands)
                policy("File Changes",symbol:"doc.badge.gearshape",key:\.fileChanges)
                policy("Browser Clicks and Form Input",symbol:"cursorarrow.click",key:\.browserChanges)
                policy("Device Data and Shortcuts",symbol:"ipad.and.iphone",key:\.phone)
            } header: { Text("Each Kind of Action") } footer: {
                Text("Ask First shows each action for your approval before Pi runs it. Never Allow blocks it and tells Pi why. Reading and searching files is always allowed. Changes apply to the next action, without restarting Pi.")
            }
            if !controls.allowedCommands.isEmpty {
                Section {
                    ForEach(controls.allowedCommands,id:\.self) { prefix in
                        Label { Text(verbatim:prefix).font(.callout.monospaced()) } icon: { Image(systemName:"terminal") }
                    }
                    .onDelete { offsets in
                    let removed = Set(offsets.compactMap { controls.allowedCommands.indices.contains($0) ? controls.allowedCommands[$0] : nil })
                    save { $0.allowedCommands.removeAll(where:removed.contains) }
                }
                } header: { Text("Commands Pi Can Always Run") } footer: {
                    Text("When commands are set to Ask First, Pi runs these without asking, including with extra arguments. Commands that chain or redirect with shell syntax still ask. Swipe to remove one.")
                }
            }
            Section {
                NavigationLink { DeviceBridgeSettings() } label: { Label("Device Files",systemImage:"folder.badge.gearshape") }
            } footer: {
                Text("Device Files sets what Pi’s iOS device tool can do with text files in PocketPi and your connected folders: read them, or also save them. Saving also follows File Changes. Photos are under Device Data and Shortcuts. Sites can have their own browser setting in the browser’s page menu on Pi’s Page, unless Browser Clicks and Form Input is set to Never Allow.")
            }
        }
        .navigationTitle("Permissions").navigationBarTitleDisplayMode(.inline)
        .onAppear { controls = AgentControls.load(); needsRepair = AgentControls.needsRepair }
        .alert("Couldn’t save permissions",isPresented:Binding(get:{ problem != nil },set:{ if !$0 { problem = nil } })) {
            Button("OK",role:.cancel) {}
        } message: { Text(verbatim:problem ?? "") }
        .haptic(.selection,trigger:controls)
    }

    private func symbol(_ level:AgentControls.Level) -> String {
        switch level {
        case .full: "lock.open"
        case .ask: "hand.raised"
        case .readOnly: "eye"
        case .custom: "slider.horizontal.3"
        }
    }

    private func policy(_ title:LocalizedStringKey,symbol:String,key:WritableKeyPath<AgentControls,String>) -> some View {
        Picker(selection:Binding(get:{ controls[keyPath:key] },set:{ value in save { $0[keyPath:key] = value } })) {
            Text("Always Allow").tag("allow")
            Text("Ask First").tag("ask")
            Text("Never Allow").tag("deny")
        } label: { Label(title,systemImage:symbol) }
    }

    private func save(_ edit:(inout AgentControls) -> Void) {
        do {
            try AgentControls.update(edit)
            controls = AgentControls.load()
        } catch { problem = error.localizedDescription }
    }
}
