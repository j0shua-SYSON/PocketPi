import SwiftUI
import WebKit

/// Window-local, in-memory drafts. Preserve the original for conflict detection
/// if the file was changed while the user was working in another section.
@MainActor final class InstructionDrafts {
    var values:[URL:(original:String,text:String)] = [:]
}

struct InstructionsEditor:View {
    let directory:URL
    var drafts:InstructionDrafts? = nil
    var filename = "AGENTS.md"
    var heading = "Instructions"
    var hint = "Pi reads these instructions when it starts a chat in this workspace."
    @Environment(\.dismiss) private var dismiss
    @State private var original:String?
    @State private var text = ""
    @State private var issue:String?
    @State private var confirmDiscard = false
    private var file:URL { directory.appendingPathComponent(filename) }
    /// Unsaved edits are protected from Back, edge swipes and swiping the sheet away.
    private var dirty:Bool { original != nil && text != original }
    var body:some View {
        Form {
            Section {
                TextEditor(text:$text).font(.body.monospaced()).frame(minHeight:220)
                    .autocorrectionDisabled().textInputAutocapitalization(.never).accessibilityLabel(Text(verbatim:heading))
            } footer: { Text(hint) }
            if let issue { Section { IssueLabel(issue) } }
        }
        .navigationTitle(heading).navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(dirty)
        .onSheetDismissAttempt(while:dirty) { confirmDiscard = true }
        .onChange(of:text) {
            guard let original else { return }
            drafts?.values[file] = dirty ? (original,text) : nil
        }
        .task {
            guard original == nil else { return }
            if let draft = drafts?.values[file] {
                original = draft.original
                text = draft.text
                return
            }
            do {
                text = FileManager.default.fileExists(atPath:file.path) ? try String(contentsOf:file,encoding:.utf8) : ""
                original = text
            } catch { issue = error.localizedDescription }
        }
        .toolbar {
            if dirty {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { confirmDiscard = true } }
            }
            ToolbarItem(placement:.confirmationAction) {
                Button("Save") {
                    do {
                        let current = FileManager.default.fileExists(atPath:file.path) ? try String(contentsOf:file,encoding:.utf8) : ""
                        guard current == original else { throw PocketError(String(localized:"This file changed in another editor. Reopen it before saving.")) }
                        if filename == "SOUL.md", text.utf8.count > 16384 { throw PocketError(String(localized:"Keep the persona under 16 KiB.")) }
                        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                        try Data(text.utf8).write(to:file,options:.atomic)
                        original = text
                        drafts?.values[file] = nil
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.keyboardShortcut("s").disabled(!dirty)
            }
        }
        .confirmationDialog("Discard your changes?",isPresented:$confirmDiscard,titleVisibility:.visible) {
            Button("Discard Changes",role:.destructive) { drafts?.values[file] = nil; text = original ?? ""; dismiss() }
            Button("Keep Editing",role:.cancel) {}
        }
    }
}

struct StorageSettings:View {
    let workspace:Workspace
    let mayClearHistory:()->Bool
    @State private var historyConfirmation = false
    @State private var revision = 0
    @State private var clearing = false
    @State private var issue:String?
    @State private var sizes:[String:Int64] = [:]
    @State private var confirmClear = false
    @State private var confirmErase = false
    var body:some View {
        List {
            ForEach(sizes.keys.sorted(),id:\.self) { title in
                LabeledContent(title,value:ByteCountFormatter.string(fromByteCount:sizes[title] ?? 0,countStyle:.file))
            }
            if let issue { IssueLabel(issue) }
            Button("Clear File History",role:.destructive) { historyConfirmation = true }
                .disabled(clearing || !mayClearHistory() || sizes["File History",default:0] == 0)
                .confirmationDialog("Clear saved file history?",isPresented:$historyConfirmation,titleVisibility:.visible) {
                    Button("Clear File History",role:.destructive) {
                        guard mayClearHistory() else { return }
                        let directory = workspace.state.appendingPathComponent("changes")
                        let retired = workspace.state.appendingPathComponent("retired-changes-" + UUID().uuidString)
                        do {
                            try FileManager.default.moveItem(at:directory,to:retired)
                            clearing = true
                            Task {
                                do { try await Task.detached(priority:.utility) { try FileManager.default.removeItem(at:retired) }.value }
                                catch { issue = error.localizedDescription }
                                clearing = false; revision += 1
                            }
                        } catch { issue = error.localizedDescription }
                    }
                } message: { Text("You will no longer be able to undo these file changes. Your working files stay in their folders.") }
            Button("Clear Website Data",role:.destructive) { confirmClear = true }
            Section {
                Button("Erase All PocketPi Data",role:.destructive) { confirmErase = true }
            } footer: {
                Text("Removes your chats, PocketPi Files, the Linux workstation and all settings, plus the provider sign-ins, API keys and secrets that iOS otherwise keeps even after the app is deleted. Folders you opened from other locations and backups in iCloud Drive aren’t touched. PocketPi closes to finish.")
            }
        }.navigationTitle("Storage").navigationBarTitleDisplayMode(.inline)
         .confirmationDialog("Erase all PocketPi data?",isPresented:$confirmErase,titleVisibility:.visible) {
             Button("Erase Everything",role:.destructive) { Task { await EraseAll.begin() } }
         } message: { Text("This can’t be undone. PocketPi will close, and opens fresh next time.") }
         .task(id:revision) {
             let folders = ["File History":[workspace.state.appendingPathComponent("changes")],"Chats":[workspace.state.appendingPathComponent("sessions")],
                            "Attachments":[workspace.documents.appendingPathComponent("Attachments")],
                            "Drafts":[workspace.support.appendingPathComponent("Drafts")],
                            "Workspace runtime":["Linux-1.8.0-v1","Linux-1.0.2-v3","PiModules-1.8.0"].map { workspace.support.appendingPathComponent($0) }]
             sizes = await Task.detached(priority:.utility) {
                 folders.mapValues { roots in
                     var total:Int64 = 0
                     for url in roots {
                         let files = FileManager.default.enumerator(at:url,includingPropertiesForKeys:[.totalFileAllocatedSizeKey,.isRegularFileKey])
                         while let file = files?.nextObject() as? URL {
                             if let values = try? file.resourceValues(forKeys:[.totalFileAllocatedSizeKey,.isRegularFileKey]), values.isRegularFile == true {
                                 total += Int64(values.totalFileAllocatedSize ?? 0)
                             }
                         }
                     }
                     return total
                 }
             }.value
         }
         .confirmationDialog("Clear cookies, cache and website storage? You will be signed out of websites.",isPresented:$confirmClear,titleVisibility:.visible) {
             Button("Clear Website Data",role:.destructive) {
                 for storage in [WKWebsiteDataStore.default(),WKWebsiteDataStore(forIdentifier:PocketBrowser.personalStoreID)] {
                     storage.removeData(ofTypes:WKWebsiteDataStore.allWebsiteDataTypes(),modifiedSince:.distantPast) {}
                 }
             }
         }
    }
}

struct PocketAbout:View {
    var body:some View {
        List {
            LabeledContent("PocketPi",value:Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "")
            LabeledContent("Build",value:Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "")
            LabeledContent("Pi",value:"1.8.0")
            Section {
                NavigationLink { SigningCheckView() } label: { Label("Signing Check",systemImage:"checkmark.seal") }
            } footer: { Text("Shows whether this build’s signature can work with Files, sharing and the Keychain.") }
            Section("Support") {
                Link("User guide",destination:URL(string:"https://github.com/j0shua-SYSON/PocketPi#readme")!)
                Link("Report an issue",destination:URL(string:"https://github.com/j0shua-SYSON/PocketPi/issues")!)
            }
            Section("Acknowledgements") {
                ForEach(["GPL-3.0","Ego-LICENSE","SwiftTerm-LICENSE","LocalModel-Licenses","Pi-LICENSE","PiMemory-LICENSE","CanvasLib-Chart-LICENSE","CanvasLib-Marked-LICENSE"],id:\.self) { name in
                    if let file = Bundle.main.url(forResource:name,withExtension:"txt") {
                        NavigationLink(name) { ScrollView { Text(verbatim:(try? String(contentsOf:file,encoding:.utf8)) ?? "").padding().textSelection(.enabled) } }
                    }
                }
            }
        }.navigationTitle("About PocketPi").navigationBarTitleDisplayMode(.inline)
    }
}
