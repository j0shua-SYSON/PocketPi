import SwiftUI

@MainActor
final class ProviderSignIn: ObservableObject, Identifiable {
    let id = UUID().uuidString
    let provider: ProviderPreset
    struct Option: Identifiable {
        let id: String
        let label: String
        let detail: String?
    }
    struct Prompt {
        let id: String
        let type: String
        let message: String
        let placeholder: String
        let options: [Option]
    }
    @Published var prompt: Prompt?
    @Published var address: URL?
    @Published var code: String?
    @Published var canCopy = true
    @Published var instructions = ""
    @Published var progress = "Starting sign-in…"
    @Published var outcome: String?
    private var browserTask = UIBackgroundTaskIdentifier.invalid
    init(_ provider:ProviderPreset) { self.provider = provider }

    func willOpenBrowser() {
        guard browserTask == .invalid else { return }
        // Give Pi time to receive the loopback redirect while the browser is in front.
        browserTask = UIApplication.shared.beginBackgroundTask(withName:"Provider sign-in") { [weak self] in
            Task { @MainActor in self?.endBrowserTask() }
        }
    }
    func endBrowserTask() {
        guard browserTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(browserTask)
        browserTask = .invalid
    }

    func receive(_ item:[String:Any]) {
        guard item["attempt"] as? String == id, outcome == nil else { return }
        if let result = item["outcome"] as? String {
            endBrowserTask()
            address = nil
            code = nil
            prompt = nil
            outcome = result
        } else if let raw = item["prompt"] as? [String:Any], let id = raw["id"] as? String,
                  let type = raw["type"] as? String, let message = raw["message"] as? String {
            let options = (raw["options"] as? [[String:String]] ?? []).compactMap { value -> Option? in
                guard let id = value["id"], let label = value["label"] else { return nil }
                return Option(id:id,label:label,detail:value["description"])
            }
            prompt = Prompt(id:id,type:type,message:message,placeholder:raw["placeholder"] as? String ?? "",options:options)
            progress = ""
        } else if let dismissed = item["dismissPrompt"] as? String, prompt?.id == dismissed {
            prompt = nil
        } else if let event = item["event"] as? [String:Any] {
            switch event["type"] as? String {
            case "auth_url", "device_code":
                let raw = event["url"] as? String ?? event["verificationUri"] as? String ?? ""
                if let url = URL(string:raw), url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil {
                    address = url
                }
                code = event["userCode"] as? String
                canCopy = event["copyCodeOnConfirm"] as? Bool ?? true
                instructions = event["instructions"] as? String ?? ""
                progress = ""
            case "progress", "info":
                progress = event["message"] as? String ?? ""
            default: break
            }
        }
    }
}

struct ProviderSignInView: View {
    private enum FocusTarget:Hashable { case prompt, outcome, browserError, browserLink, code }
    @ObservedObject var flow:ProviderSignIn
    let answer:(String,String) -> Void
    let close:() -> Void
    @State private var response = ""
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AccessibilityFocusState(for:.voiceOver) private var focus:FocusTarget?
    @State private var openFailed = false
    var body:some View {
        NavigationStack {
            Form {
                if let result = flow.outcome {
                    Section {
                        Label(result == "connected" ? "Connected to " + flow.provider.name : result == "cancelled" ? "Sign-in cancelled" : "Sign-in could not finish",
                              systemImage:result == "connected" ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .accessibilityFocused($focus,equals:.outcome)
                        if result == "failed" { Text("Start sign-in again to request a new code.").foregroundStyle(.secondary) }
                    }
                } else {
                    if let code = flow.code {
                        Section("Verification code") {
                            Text(verbatim:code).font(.title2.monospaced().weight(.semibold)).textSelection(.enabled)
                                .accessibilityFocused($focus,equals:.code)
                            if flow.canCopy { Button("Copy code",systemImage:"doc.on.doc") { UIPasteboard.general.string = code } }
                        }
                    }
                    if let url = flow.address {
                        Section {
                            Button("Open sign-in page",systemImage:"arrow.up.forward.app") {
                                flow.willOpenBrowser()
                                openURL(url) { opened in
                                    openFailed = !opened
                                    if !opened { flow.endBrowserTask() }
                                }
                            }.accessibilityFocused($focus,equals:.browserLink)
                            Text(verbatim:url.host ?? "").font(.caption).foregroundStyle(.secondary)
                            if openFailed {
                                Text("The browser could not open this page.").foregroundStyle(.secondary)
                                    .accessibilityFocused($focus,equals:.browserError)
                                Button("Copy sign-in link",systemImage:"doc.on.doc") { UIPasteboard.general.url = url }
                            }
                        } footer: { Text(verbatim:flow.instructions.isEmpty ? "After authorizing in your browser, return to PocketPi." : flow.instructions) }
                    }
                    if let prompt = flow.prompt {
                        Section {
                            if prompt.type == "manual_code" {
                                DisclosureGroup {
                                    SecureField("Authorization code or redirect URL",text:$response)
                                    Button("Continue") { submit(prompt.id,response) }
                                        .disabled(response.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                                } label: {
                                    Text("Enter a code manually").accessibilityFocused($focus,equals:.prompt)
                                }
                            } else if prompt.type == "select" {
                                ForEach(prompt.options) { option in
                                    Button { submit(prompt.id,option.id) } label: {
                                        VStack(alignment:.leading) {
                                            Text(verbatim:option.label)
                                            if let detail = option.detail { Text(verbatim:detail).font(.caption).foregroundStyle(.secondary) }
                                        }
                                    }
                                }
                            } else {
                                let placeholder = Text(verbatim:prompt.placeholder.isEmpty ? prompt.message : prompt.placeholder)
                                if prompt.type == "secret" { SecureField(prompt.message,text:$response,prompt:placeholder) }
                                else { TextField(prompt.message,text:$response,prompt:placeholder) }
                                Button("Continue") { submit(prompt.id,response) }
                            }
                        } header: {
                            if prompt.type != "manual_code" {
                                Text(verbatim:prompt.message).textCase(nil).accessibilityFocused($focus,equals:.prompt)
                            }
                        }
                    }
                    if !flow.progress.isEmpty {
                        HStack(spacing:12) { ProgressView(); Text(verbatim:flow.progress).foregroundStyle(.secondary) }
                    }
                }
            }
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .navigationTitle(flow.provider.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(flow.outcome == nil ? "Cancel" : "Done",action:close) }
            .onChange(of:scenePhase) { _,phase in
                if phase == .active {
                    flow.endBrowserTask()
                    if flow.outcome != nil { focus = .outcome }
                }
            }
            .onChange(of:openFailed) { _,failed in if failed { focus = .browserError } }
            .onChange(of:flow.outcome,initial:true) { _,result in if result != nil { focus = .outcome } }
            .onChange(of:flow.address,initial:true) { _,url in
                if url != nil && (flow.prompt == nil || flow.prompt?.type == "manual_code") {
                    focus = flow.code == nil ? .browserLink : .code
                }
            }
            .onChange(of:flow.prompt?.id,initial:true) { _,id in
                response = ""
                if id != nil && (flow.prompt?.type != "manual_code" || flow.address == nil) { focus = .prompt }
            }
        }
    }
    private func submit(_ id:String,_ value:String) {
        guard id == flow.prompt?.id else { return }
        flow.prompt = nil
        flow.progress = "Waiting for the provider…"
        response = ""
        answer(id,value)
    }
}
