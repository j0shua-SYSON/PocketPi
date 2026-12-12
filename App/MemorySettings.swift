import SwiftUI

struct MemorySettings: View {
    struct Preferences: Codable, Equatable {
        var memory = true
        var persona = true
    }
    let directory: URL
    @State private var prefs = Preferences()
    @State private var loaded = false
    @State private var issue: String?
    private var file: URL { directory.appendingPathComponent("memory-preferences.json") }

    private func toggle(_ path: WritableKeyPath<Preferences,Bool>) -> Binding<Bool> {
        Binding(get:{ prefs[keyPath:path] },set:{ value in
            var updated = prefs
            updated[keyPath:path] = value
            do {
                try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                try JSONEncoder().encode(updated).write(to:file,options:.atomic)
                prefs = updated; issue = nil
            } catch { issue = error.localizedDescription }
        })
    }
    var body: some View {
        Form {
            if !loaded, let issue {
                Section {
                    IssueLabel(issue)
                    Button("Reset Both Switches to Off") {
                        do {
                            let saved = Preferences(memory:false,persona:false)
                            try JSONEncoder().encode(saved).write(to:file,options:.atomic)
                            prefs = saved; loaded = true; self.issue = nil
                        } catch { self.issue = error.localizedDescription }
                    }
                } footer: { Text("Memory and persona are paused. Your Markdown files are unchanged.") }
            } else {
                Section {
                    Toggle("Use Cross-Session Memory",isOn:toggle(\.memory))
                    NavigationLink("Edit Shared Memory") {
                        InstructionsEditor(directory:directory.appendingPathComponent("memory"),filename:"MEMORY.md",heading:"Shared Memory",hint:"Pi recalls this index across chats. Use it for preferences and decisions you want to keep.")
                    }
                } footer: { Text("The bundled pi-memory extension stores Markdown locally. It can also use project memory in trusted folders. Use /memory in chat to inspect it.") }
                Section {
                    Toggle("Use Persona",isOn:toggle(\.persona))
                    NavigationLink("Edit SOUL.md") {
                        InstructionsEditor(directory:directory,filename:"SOUL.md",heading:"Persona",hint:"Describe how Pi should work and communicate with you. Changes apply to your next message.")
                    }
                } footer: { Text("Enabled memory and persona become part of the context sent to your selected model provider.") }
                if let issue { IssueLabel(issue) }
            }
        }.navigationTitle("Memory and Persona").navigationBarTitleDisplayMode(.inline).onAppear {
            do {
                if FileManager.default.fileExists(atPath:file.path) { prefs = try JSONDecoder().decode(Preferences.self,from:Data(contentsOf:file)) }
                loaded = true; issue = nil
            } catch { loaded = false; issue = error.localizedDescription }
        }
    }
}
