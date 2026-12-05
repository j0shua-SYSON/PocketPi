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
    init(_ provider:ProviderPreset) { self.provider = provider }

    func receive(_ item:[String:Any]) {
        guard item["attempt"] as? String == id, outcome == nil else { return }
        if let result = item["outcome"] as? String {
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
    @ObservedObject var flow:ProviderSignIn
    let answer:(String,String) -> Void
    let close:() -> Void
    @State private var response = ""
    @Environment(\.openURL) private var openURL
    @State private var openFailed = false
    var body:some View {
        NavigationStack {
            Form {
                if let result = flow.outcome {
                    Section {
                        Label(result == "connected" ? "Connected to " + flow.provider.name : result == "cancelled" ? "Sign-in cancelled" : "Sign-in could not finish",
                              systemImage:result == "connected" ? "checkmark.circle.fill" : "exclamationmark.circle")
                        if result == "failed" { Text("Start sign-in again to request a new code.").foregroundStyle(.secondary) }
                    }
                } else {
                    if let code = flow.code {
                        Section("Verification code") {
                            Text(verbatim:code).font(.title2.monospaced().weight(.semibold)).textSelection(.enabled)
                            if flow.canCopy { Button("Copy code",systemImage:"doc.on.doc") { UIPasteboard.general.string = code } }
                        }
                    }
                    if let url = flow.address {
                        Section {
                            Button("Open sign-in page",systemImage:"arrow.up.forward.app") {
                                openURL(url) { opened in openFailed = !opened }
                            }
                            Text(verbatim:url.host ?? "").font(.caption).foregroundStyle(.secondary)
                            if openFailed {
                                Text("The browser could not open this page.").foregroundStyle(.secondary)
                                Button("Copy sign-in link",systemImage:"doc.on.doc") { UIPasteboard.general.url = url }
                            }
                        } footer: { if !flow.instructions.isEmpty { Text(verbatim:flow.instructions) } }
                    }
                    if let prompt = flow.prompt {
                        Section {
                            if prompt.type == "select" {
                                ForEach(prompt.options) { option in
                                    Button { submit(prompt.id,option.id) } label: {
                                        VStack(alignment:.leading) {
                                            Text(verbatim:option.label)
                                            if let detail = option.detail { Text(verbatim:detail).font(.caption).foregroundStyle(.secondary) }
                                        }
                                    }
                                }
                            } else {
                                if ["secret","manual_code"].contains(prompt.type) {
                                    SecureField(prompt.placeholder.isEmpty ? "Code or redirect URL" : prompt.placeholder,text:$response)
                                } else { TextField(prompt.placeholder,text:$response) }
                                Button("Continue") { submit(prompt.id,response) }
                            }
                        } header: { Text(verbatim:prompt.message).textCase(nil) }
                    }
                    if !flow.progress.isEmpty {
                        HStack(spacing:12) { ProgressView(); Text(verbatim:flow.progress).foregroundStyle(.secondary) }
                    }
                }
            }
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .navigationTitle(flow.provider.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(flow.outcome == nil ? "Cancel" : "Done",action:close) }
            .onChange(of:flow.prompt?.id) { _,_ in response = "" }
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
