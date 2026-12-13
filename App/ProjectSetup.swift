import SwiftUI
import CryptoKit

/// `.pocketpi/setup.sh` in a project installs what it needs in the Linux workstation (packages, tools,
/// dependencies), so a cloned or restored project works on this device. It only runs when the person asks.
enum ProjectSetup {
    static let relativePath = ".pocketpi/setup.sh"
    static func script(in root:URL) -> URL? {
        let file = root.appendingPathComponent(relativePath)
        return FileManager.default.fileExists(atPath:file.path) ? file : nil
    }
    static func digest(_ file:URL) -> String? {
        guard let data = try? Data(contentsOf:file) else { return nil }
        return SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }
    private static func key(_ folder:UUID?) -> String { "setupRun." + (folder?.uuidString ?? "workspace") }
    /// Whether this exact script already ran successfully for this folder on this device.
    static func isCurrent(_ file:URL,folder:UUID?) -> Bool {
        guard let digest = digest(file) else { return false }
        return UserDefaults.standard.string(forKey:key(folder)) == digest
    }
    static func markRun(_ file:URL,folder:UUID?) {
        if let digest = digest(file) { UserDefaults.standard.set(digest,forKey:key(folder)) }
    }
}

/// Review and run a project's setup script, with its output as it runs.
struct ProjectSetupView: View {
    @Bindable var book: Notebook
    let script: URL
    @Environment(\.dismiss) private var dismiss
    @State private var source:String?
    @State private var reviewedDigest:String?
    @State private var reviewedFolder:UUID?
    @State private var output = ""
    @State private var running = false
    @State private var result: Int32?
    @State private var problem: String?
    var body: some View {
        NavigationStack {
            List {
                scriptSection
                outputSection
            }
            .navigationTitle("Project Setup").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { closeAction }
                ToolbarItem(placement:.confirmationAction) { runAction }
            }
            .interactiveDismissDisabled(running)
            .haptic(.success,trigger:result) { _,new in new == 0 }
            .haptic(.error,trigger:result) { _,new in new != nil && new != 0 }
            .task { if source == nil { readScript() } }
        }
    }
    @ViewBuilder private var closeAction:some View {
        if result == nil {
            Button("Cancel") { dismiss() }.disabled(running)
        } else {
            SheetClose { dismiss() }
        }
    }

    @ViewBuilder private var runAction:some View {
        if running {
            ProgressView()
        } else {
            Button {
                Task { await run() }
            } label: {
                if result == nil { Text("Run") } else { Text("Run Again") }
            }.disabled(reviewedDigest == nil || source?.isEmpty != false)
        }
    }

    private var scriptSection:some View {
        Section {
            if let source {
                Text(verbatim:source.isEmpty ? String(localized:"The script is empty.") : source)
                    .font(.footnote.monospaced()).textSelection(.enabled)
                    .frame(maxWidth:.infinity,alignment:.leading)
            } else if problem == nil { ProgressView() }
        } header: { Text(verbatim:ProjectSetup.relativePath).textCase(nil) } footer: {
            Text("This runs with sh in the project folder, with the same access as Pi. Read it before running a script from someone else.")
        }
    }

    @ViewBuilder private var outputSection:some View {
        if running || !output.isEmpty || result != nil || problem != nil {
            Section {
                if let problem { IssueLabel(problem) }
                if let result {
                    Label(result == 0 ? "Setup finished." : "Setup stopped with exit status \(result).",
                          systemImage:result == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(result == 0 ? Color.green : Color.orange)
                }
                if !output.isEmpty {
                    Text(verbatim:output).font(.footnote.monospaced()).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading)
                }
            } header: {
                HStack { Text("Output"); Spacer(); if running { ProgressView().controlSize(.small) } }
            }
        }
    }

    private func readScript() {
        do {
            let data = try Data(contentsOf:script)
            guard let text = String(data:data,encoding:.utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            source = text
            reviewedDigest = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
            reviewedFolder = book.currentFolder
        } catch {
            problem = error.localizedDescription
        }
    }
    private func run() async {
        guard !running,let reviewedDigest,reviewedFolder == book.currentFolder,
              reviewedDigest == ProjectSetup.digest(script) else {
            problem = String(localized:"The project or script changed. Reopen Project Setup to review it.")
            return
        }
        running = true; output = ""; result = nil; problem = nil
        defer { running = false }
        let folder = book.currentFolder
        do {
            let outcome = try await book.rpc.run("sh " + Shell.quote(ProjectSetup.relativePath),in:folder,timeout:1800) { chunk in
                Task { @MainActor in
                    output += chunk
                    if output.utf8.count > 200_000 { output = String(output.suffix(150_000)) }
                }
            }
            output = outcome.output
            result = outcome.status
            if outcome.succeeded, reviewedDigest == ProjectSetup.digest(script) { ProjectSetup.markRun(script,folder:folder) }
        } catch { problem = error.localizedDescription }
    }
}
