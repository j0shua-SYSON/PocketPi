import SwiftUI
import AuthenticationServices

@MainActor
final class ProviderSignIn: NSObject, ObservableObject, Identifiable, ASWebAuthenticationPresentationContextProviding {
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
    @Published private(set) var failureReason:String?
    @Published private(set) var browserOpen = false
    private var browserSession:ASWebAuthenticationSession?
    private weak var anchor:UIWindow?
    init(_ provider:ProviderPreset) { self.provider = provider }

    func presentBrowser(for url:URL) -> Bool {
        guard browserSession == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where:{ $0.activationState == .foregroundActive }),
              let window = scene.keyWindow else { return false }
        anchor = window
        let session = ASWebAuthenticationSession(url:url,callbackURLScheme:nil) { [weak self] _,_ in
            Task { @MainActor in
                self?.browserSession = nil
                self?.browserOpen = false
            }
        }
        session.presentationContextProvider = self
        browserSession = session
        browserOpen = session.start()
        if !browserOpen { browserSession = nil }
        return browserOpen
    }
    func presentationAnchor(for session:ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor ?? ASPresentationAnchor()
    }
    func endBrowserTask() {
        browserSession?.cancel()
        browserSession = nil
        browserOpen = false
    }

    func receive(_ item:[String:Any]) {
        guard item["attempt"] as? String == id, outcome == nil else { return }
        if let result = item["outcome"] as? String {
            endBrowserTask()
            address = nil
            code = nil
            prompt = nil
            failureReason = item["message"] as? String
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
    let retry:() -> Void
    /// False while Pi restarts after a failed attempt; a new sign-in can start once it's back.
    var canRetry = true
    @State private var response = ""
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AccessibilityFocusState(for:.voiceOver) private var focus:FocusTarget?
    @State private var openFailed = false
    @FocusState private var typing:Bool
    @State private var confirmCancel = false
    @State private var opened = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body:some View {
        Group {
            Form {
                if let result = flow.outcome {
                    Section {
                        Label(result == "connected" ? "Connected to " + flow.provider.name : result == "cancelled" ? "Sign-in canceled" : "Sign-in could not finish",
                              systemImage:result == "connected" ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .accessibilityFocused($focus,equals:.outcome)
                        if result == "failed" {
                            Text(flow.failureReason ?? "The provider did not finish sign-in.").foregroundStyle(.secondary)
                            Button(action:retry) {
                                HStack(spacing:PocketSpacing.small) {
                                    Text("Try Again")
                                    if !canRetry { Spacer(); ProgressView().accessibilityHidden(true) }
                                }
                            }.disabled(!canRetry)
                             .accessibilityHint(canRetry ? "" : "Available when Pi has restarted.")
                        }
                    }
                } else {
                    if let code = flow.code {
                        Section("Verification Code") {
                            Text(verbatim:code).font(.title2.monospaced().weight(.semibold)).textSelection(.enabled)
                                .speechSpellsOutCharacters().accessibilityFocused($focus,equals:.code)
                            if flow.canCopy, flow.address == nil { Button("Copy Code",systemImage:"doc.on.doc") { UIPasteboard.general.setItems([["public.utf8-plain-text":code]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)]) } }
                        }
                    }
                    if let url = flow.address {
                        Section {
                            Button(flow.canCopy && flow.code != nil ? "Copy code and open" : "Open sign-in page",systemImage:"arrow.up.forward.app") {
                                if flow.canCopy, let code = flow.code { UIPasteboard.general.setItems([["public.utf8-plain-text":code]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)]) }
                                openFailed = !flow.presentBrowser(for:url); opened = !openFailed
                            }.accessibilityFocused($focus,equals:.browserLink)
                            if openFailed {
                                Text("The browser could not open this page.").foregroundStyle(.secondary)
                                    .accessibilityFocused($focus,equals:.browserError)
                                Button("Copy Sign-in Link",systemImage:"doc.on.doc") { UIPasteboard.general.url = url }
                            }
                        } footer: {
                            VStack(alignment:.leading) {
                                if let host = url.host { Text(verbatim:host) }
                                Text(verbatim:flow.instructions.isEmpty ? String(localized:"After authorizing in your browser, return to PocketPi.") : flow.instructions)
                            }
                        }
                    }
                    if opened && flow.progress.isEmpty { DelayedProgress("Waiting for confirmation…") }
                    if let prompt = flow.prompt {
                        Section {
                            if prompt.type == "manual_code" {
                                TextField("Authorization code or redirect URL",text:$response).textContentType(.oneTimeCode)
                                    .focused($typing).submitLabel(.continue).onSubmit { if !response.isEmpty { submit(prompt.id,response) } }
                                    Button("Continue") { submit(prompt.id,response) }
                                        .disabled(response.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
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
                                Group {
                                    if prompt.type == "secret" { SecureField(prompt.message,text:$response,prompt:placeholder) }
                                    else { TextField(prompt.message,text:$response,prompt:placeholder) }
                                }.focused($typing).submitLabel(.continue)
                                 .onSubmit { if !response.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { submit(prompt.id,response) } }
                                Button("Continue") { submit(prompt.id,response) }.disabled(response.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                            }
                        } header: {
                            if prompt.type == "manual_code" { Text("Enter a code manually").accessibilityFocused($focus,equals:.prompt) } else {
                                Text(verbatim:prompt.message).textCase(nil).accessibilityFocused($focus,equals:.prompt)
                            }
                        }
                    }
                    if !flow.progress.isEmpty {
                        HStack(spacing:PocketSpacing.control) { ProgressView(); Text(verbatim:flow.progress).foregroundStyle(.secondary) }
                    }
                }
            }
            .animation(.pocketLayout(reduceMotion),value:flow.prompt?.id)
            .animation(.pocketLayout(reduceMotion),value:flow.outcome)
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .navigationTitle(flow.provider.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if flow.outcome == nil { ToolbarItem(placement:.cancellationAction) { Button("Cancel") { confirmCancel = true }.keyboardShortcut(.cancelAction).accessibilityIdentifier("cancel-provider-sign-in") } }
                else { ToolbarItem(placement:.topBarTrailing) { SheetClose(action:close) } }
            }
            .confirmationDialog("Cancel sign-in?",isPresented:$confirmCancel,titleVisibility:.visible) {
                Button("End Sign-in",role:.destructive,action:close)
                Button("Keep Signing in",role:.cancel) {}
            }
            .onChange(of:scenePhase) { _,phase in
                if phase == .active {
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
                typing = id != nil && flow.prompt?.type != "manual_code" && flow.prompt?.type != "select"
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
